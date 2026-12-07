// OpenVision OC - UpgradeTests.swift
// NIOGatewayTransport against a minimal WebSocket server on loopback. The gateway writes its 101
// response and connect.challenge in the same tick, so both can arrive in one read, and the
// transport must keep the frame that follows the 101 (docs/fork/DECISIONS.md 52).

import Crypto
import Foundation
@testable import GatewayProbe
import NIOCore
import NIOPosix
import Testing

struct UpgradeTests {
    static let challenge = #"{"type":"event","event":"connect.challenge","payload":{"nonce":"n","ts":1}}"#

    @Test("A frame that arrives in the same read as the 101 response is received")
    func frameWithUpgradeResponse() async throws {
        let text = try await firstText(frameSentWithResponse: true)
        #expect(text == Self.challenge)
    }

    @Test("A frame that arrives after the 101 response is received")
    func frameAfterUpgradeResponse() async throws {
        let text = try await firstText(frameSentWithResponse: false)
        #expect(text == Self.challenge)
    }

    /// Opens a socket to a fresh server and returns the first text it receives within 10 s.
    private func firstText(frameSentWithResponse: Bool) async throws -> String? {
        let server = try await UpgradeServer.start(frame: Self.challenge, sentWithResponse: frameSentWithResponse)
        defer { server.close() }
        let url = try #require(URL(string: "ws://127.0.0.1:\(server.port)/"))
        let socket = try await NIOGatewayTransport().openSocket(url)
        return await withTaskGroup(of: String?.self) { group in
            group.addTask { try? await socket.receive() }
            group.addTask {
                try? await Task.sleep(for: .seconds(10))
                return nil
            }
            let first = await group.next() ?? nil
            // Ends a receive() that is still waiting.
            socket.drop()
            group.cancelAll()
            return first
        }
    }
}

/// A WebSocket server for one test. It answers the upgrade request with a 101 and sends `frame`,
/// in the same write as the response or 100 ms after it.
final class UpgradeServer: Sendable {
    let port: Int
    private let channel: any Channel

    private init(port: Int, channel: any Channel) {
        self.port = port
        self.channel = channel
    }

    static func start(frame: String, sentWithResponse: Bool) async throws -> UpgradeServer {
        let channel = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(
                        UpgradeResponder(frame: frame, sentWithResponse: sentWithResponse)
                    )
                }
            }
            .bind(host: "127.0.0.1", port: 0)
            .get()
        guard let port = channel.localAddress?.port else {
            throw ProbeFailure("the test server has no port")
        }
        return UpgradeServer(port: port, channel: channel)
    }

    func close() {
        channel.close(promise: nil)
    }
}

/// Reads the upgrade request and answers it once.
private final class UpgradeResponder: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer

    /// RFC 6455's GUID for `Sec-WebSocket-Accept`.
    private static let acceptGUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

    private let frame: String
    private let sentWithResponse: Bool
    private var request = ""
    private var answered = false

    init(frame: String, sentWithResponse: Bool) {
        self.frame = frame
        self.sentWithResponse = sentWithResponse
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard !answered else { return }
        var buffer = unwrapInboundIn(data)
        request += buffer.readString(length: buffer.readableBytes) ?? ""
        guard request.contains("\r\n\r\n"), let key = Self.key(in: request) else { return }
        answered = true

        let digest = Insecure.SHA1.hash(data: Data((key + Self.acceptGUID).utf8))
        let accept = Data(digest).base64EncodedString()
        var response = context.channel.allocator.buffer(capacity: 256)
        response.writeString(
            "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                + "Sec-WebSocket-Accept: \(accept)\r\n\r\n"
        )
        var textFrame = context.channel.allocator.buffer(capacity: 256)
        Self.writeTextFrame(frame, to: &textFrame)

        if sentWithResponse {
            response.writeBuffer(&textFrame)
            context.writeAndFlush(wrapOutboundOut(response), promise: nil)
        } else {
            context.writeAndFlush(wrapOutboundOut(response), promise: nil)
            let channel = context.channel
            let later = textFrame
            context.eventLoop.scheduleTask(in: .milliseconds(100)) {
                channel.writeAndFlush(later, promise: nil)
            }
        }
    }

    /// The request's `Sec-WebSocket-Key`.
    private static func key(in request: String) -> String? {
        for line in request.split(separator: "\r\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2, parts[0].lowercased() == "sec-websocket-key" {
                return parts[1].trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    /// An unmasked, final text frame, as a server sends it.
    private static func writeTextFrame(_ text: String, to buffer: inout ByteBuffer) {
        let payload = Array(text.utf8)
        buffer.writeInteger(UInt8(0x81))
        if payload.count < 126 {
            buffer.writeInteger(UInt8(payload.count))
        } else {
            buffer.writeInteger(UInt8(126))
            buffer.writeInteger(UInt16(clamping: payload.count))
        }
        buffer.writeBytes(payload)
    }
}
