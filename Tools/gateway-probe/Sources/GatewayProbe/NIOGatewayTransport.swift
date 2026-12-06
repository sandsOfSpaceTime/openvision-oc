//===----------------------------------------------------------------------===//
//
// This source file is part of the SwiftNIO open source project
//
// Copyright (c) 2017-2021 Apple Inc. and the SwiftNIO project authors
// Licensed under Apache License v2.0
//
// See LICENSE.txt for license information
// See CONTRIBUTORS.txt for the list of SwiftNIO project authors
//
// SPDX-License-Identifier: Apache-2.0
//
//===----------------------------------------------------------------------===//
//
// OpenVision OC - NIOGatewayTransport.swift
// Adapted from swift-nio 2.105.3's Sources/NIOWebSocketClient/Client.swift (Apache 2.0; see
// THIRD_PARTY_NOTICES.md). The upgrade to a WebSocket is the example's. Changes: it serves OVCore's
// GatewayTransport for the contract test (docs/fork/DECISIONS.md 41): any ws:// host, port and
// path; 16 MiB frames with fragments aggregated; client frames masked; pings answered with pongs;
// the close handshake answered, and its code and reason passed on; a drop that closes the TCP
// connection with no close frame; and bytes that arrive with the 101 response kept, not dropped
// (docs/fork/DECISIONS.md 52). Plain ws:// only: the gateway it tests is in the same container.

import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOWebSocket
import OVCore
import Synchronization

/// Opens plain `ws://` gateway sockets with swift-nio.
struct NIOGatewayTransport: GatewayTransport {
    /// The largest message a socket accepts, as the app's transport sets it.
    static let maximumMessageSize = URLSessionGatewayTransport.maximumMessageSize

    private enum UpgradeResult {
        case websocket(NIOAsyncChannel<WebSocketFrame, WebSocketFrame>)
        case notUpgraded
    }

    func open(_ url: URL) async throws -> any GatewaySocket {
        try await openSocket(url)
    }

    func openSocket(_ url: URL) async throws -> NIOGatewaySocket {
        guard url.scheme == "ws", let host = url.host(), let port = url.port else {
            throw ProbeFailure("GATEWAY_PROBE_URL must be ws://host:port")
        }
        let requestHead = Self.upgradeRequest(url, host: host, port: port)

        let upgradeResult: EventLoopFuture<UpgradeResult> = try await ClientBootstrap(
            group: MultiThreadedEventLoopGroup.singleton
        )
        .connectTimeout(.seconds(10))
        .connect(host: host, port: port) { channel in
            channel.eventLoop.makeCompletedFuture {
                var configuration = NIOUpgradableHTTPClientPipelineConfiguration(
                    upgradeConfiguration: Self.upgradeConfiguration(requestHead)
                )
                // The gateway sends connect.challenge right behind the 101. When both arrive in one
                // read, the default (.dropBytes) would throw the challenge away (DECISIONS.md 52).
                configuration.leftOverBytesStrategy = .forwardBytes
                return try channel.pipeline.syncOperations.configureUpgradableHTTPClientPipeline(
                    configuration: configuration
                )
            }
        }

        switch try await upgradeResult.get() {
        case let .websocket(channel):
            return NIOGatewaySocket.start(channel)
        case .notUpgraded:
            throw GatewaySocketClosed(code: GatewaySocketClosed.abnormalClosure, reason: "upgrade refused")
        }
    }

    /// The GET that asks for the upgrade: the URL's path and query, and its host and port.
    private static func upgradeRequest(_ url: URL, host: String, port: Int) -> HTTPRequestHead {
        var target = url.path(percentEncoded: true)
        if target.isEmpty {
            target = "/"
        }
        if let query = url.query(percentEncoded: true) {
            target += "?" + query
        }

        var headers = HTTPHeaders()
        headers.add(name: "Host", value: "\(host):\(port)")
        headers.add(name: "Content-Length", value: "0")

        return HTTPRequestHead(
            version: .http1_1,
            method: .GET,
            uri: target,
            headers: headers
        )
    }

    /// The example's upgrader, with 16 MiB frames and fragments aggregated.
    private static func upgradeConfiguration(
        _ requestHead: HTTPRequestHead
    ) -> NIOTypedHTTPClientUpgradeConfiguration<UpgradeResult> {
        let maximumSize = maximumMessageSize
        let upgrader = NIOTypedWebSocketClientUpgrader<UpgradeResult>(
            maxFrameSize: maximumSize,
            upgradePipelineHandler: { channel, _ in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(NIOWebSocketFrameAggregator(
                        minNonFinalFragmentSize: 0,
                        maxAccumulatedFrameCount: 4_096,
                        maxAccumulatedFrameSize: maximumSize
                    ))
                    let asyncChannel = try NIOAsyncChannel<WebSocketFrame, WebSocketFrame>(
                        wrappingChannelSynchronously: channel
                    )
                    return UpgradeResult.websocket(asyncChannel)
                }
            }
        )

        return NIOTypedHTTPClientUpgradeConfiguration(
            upgradeRequestHead: requestHead,
            upgraders: [upgrader],
            notUpgradingCompletionHandler: { channel in
                channel.eventLoop.makeCompletedFuture {
                    UpgradeResult.notUpgraded
                }
            }
        )
    }
}

/// One WebSocket. A task reads frames into a queue that `receive()` takes from, and writes the
/// frames `send` and the pongs queue up, in order.
final class NIOGatewaySocket: GatewaySocket, Sendable {
    /// How long to wait for the gateway's answer to a close frame before closing the connection.
    private static let closeHandshakeTimeout = TimeAmount.seconds(3)

    private struct State {
        var received: [String] = []
        var receiver: CheckedContinuation<String, any Error>?
        /// Set once the socket is finished; `receive()` throws it after the queue is empty.
        var closed: GatewaySocketClosed?
        /// True once this side sent a close frame.
        var closeSent = false
    }

    private let state = Mutex(State())
    private let channel: any Channel
    private let outgoing: AsyncStream<WebSocketFrame>.Continuation

    private init(channel: any Channel, outgoing: AsyncStream<WebSocketFrame>.Continuation) {
        self.channel = channel
        self.outgoing = outgoing
    }

    static func start(_ asyncChannel: NIOAsyncChannel<WebSocketFrame, WebSocketFrame>) -> NIOGatewaySocket {
        let (frames, outgoing) = AsyncStream.makeStream(of: WebSocketFrame.self, bufferingPolicy: .unbounded)
        let socket = NIOGatewaySocket(channel: asyncChannel.channel, outgoing: outgoing)
        Task {
            do {
                try await asyncChannel.executeThenClose { inbound, outbound in
                    try await withThrowingTaskGroup(of: Void.self) { group in
                        group.addTask {
                            for await frame in frames {
                                try await outbound.write(frame)
                            }
                        }
                        for try await frame in inbound {
                            guard socket.handle(frame) else { break }
                        }
                        outgoing.finish()
                        try await group.waitForAll()
                    }
                }
            } catch {
                // The connection failed or was cut; finish() below reports it.
            }
            outgoing.finish()
            socket.finish(GatewaySocketClosed(code: GatewaySocketClosed.abnormalClosure, reason: ""))
        }
        return socket
    }

    // MARK: GatewaySocket

    func send(_ text: String) async throws {
        let frame = WebSocketFrame(fin: true, opcode: .text, maskKey: .random(), data: ByteBuffer(string: text))
        guard case .enqueued = outgoing.yield(frame) else {
            throw state.withLock { $0.closed } ?? GatewaySocketClosed(
                code: GatewaySocketClosed.abnormalClosure,
                reason: ""
            )
        }
    }

    func receive() async throws -> String {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, any Error>) in
            enum Next {
                case text(String)
                case closed(GatewaySocketClosed)
                case wait
            }
            let next = state.withLock { state -> Next in
                if !state.received.isEmpty {
                    return .text(state.received.removeFirst())
                }
                if let closed = state.closed {
                    return .closed(closed)
                }
                state.receiver = continuation
                return .wait
            }
            switch next {
            case let .text(text):
                continuation.resume(returning: text)
            case let .closed(closed):
                continuation.resume(throwing: closed)
            case .wait:
                break
            }
        }
    }

    /// Sends a close frame, then closes the connection when the gateway answers, or after 3 s.
    func close(code: Int, reason: String) async {
        let alreadySent = state.withLock { state in
            defer { state.closeSent = true }
            return state.closeSent
        }
        guard !alreadySent else { return }
        outgoing.yield(Self.closeFrame(code: code, reason: reason))
        outgoing.finish()
        let channel = channel
        channel.eventLoop.scheduleTask(in: Self.closeHandshakeTimeout) {
            channel.close(promise: nil)
        }
    }

    // MARK: For the probe

    /// Closes the TCP connection with no close frame, as a network drop would.
    func drop() {
        state.withLock { $0.closeSent = true }
        channel.close(promise: nil)
    }

    // MARK: Frames

    /// Handles one inbound frame on the reading task. Returns false once the socket is closing.
    private func handle(_ frame: WebSocketFrame) -> Bool {
        switch frame.opcode {
        case .text, .binary:
            guard let text = String(bytes: frame.unmaskedData.readableBytesView, encoding: .utf8) else {
                return true
            }
            deliver(text)
            return true
        case .ping:
            outgoing.yield(WebSocketFrame(fin: true, opcode: .pong, maskKey: .random(), data: frame.unmaskedData))
            return true
        case .connectionClose:
            var data = frame.unmaskedData
            let code = data.readInteger(as: UInt16.self).map(Int.init) ?? 1_005
            let reason = data.readString(length: data.readableBytes) ?? ""
            let answer = state.withLock { state in
                defer { state.closeSent = true }
                return !state.closeSent
            }
            if answer {
                outgoing.yield(Self.closeFrame(code: code == 1_005 ? 1_000 : code, reason: ""))
            }
            finish(GatewaySocketClosed(code: code, reason: reason))
            return false
        default:
            return true
        }
    }

    private func deliver(_ text: String) {
        let receiver = state.withLock { state -> CheckedContinuation<String, any Error>? in
            guard state.closed == nil else { return nil }
            if let receiver = state.receiver {
                state.receiver = nil
                return receiver
            }
            state.received.append(text)
            return nil
        }
        receiver?.resume(returning: text)
    }

    /// Records how the socket ended, unless it already has, and fails a waiting `receive()`.
    private func finish(_ closed: GatewaySocketClosed) {
        let receiver = state.withLock { state -> CheckedContinuation<String, any Error>? in
            guard state.closed == nil else { return nil }
            state.closed = closed
            defer { state.receiver = nil }
            return state.receiver
        }
        receiver?.resume(throwing: closed)
    }

    private static func closeFrame(code: Int, reason: String) -> WebSocketFrame {
        var data = ByteBuffer()
        data.writeInteger(UInt16(clamping: code))
        data.writeString(reason)
        return WebSocketFrame(fin: true, opcode: .connectionClose, maskKey: .random(), data: data)
    }
}
