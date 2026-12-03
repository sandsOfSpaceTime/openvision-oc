// OpenVision OC - ScriptedTransport.swift
// A test transport for GatewayClient (docs/fork/PLAN.md section 12): it records every socket the
// client opens, every frame it sends and how it closes them, and lets the test deliver frames and
// server closes. Waiters work like OpenClawKit's FakeGatewayWebSocketTask (OpenClaw 2026.11.3, MIT;
// see THIRD_PARTY_NOTICES.md): tests await what the client does instead of sleeping.

import Foundation
@testable import OVCore
import Synchronization

/// Opens `ScriptedSocket`s.
final class ScriptedTransport: GatewayTransport, Sendable {
    private struct Waiter {
        let index: Int
        let continuation: CheckedContinuation<ScriptedSocket, Never>
    }

    private struct State {
        var sockets: [ScriptedSocket] = []
        var waiters: [Waiter] = []
        var failuresLeft = 0
    }

    private let state = Mutex(State())

    /// How many sockets the client has opened.
    var openCount: Int {
        state.withLock { $0.sockets.count }
    }

    /// Makes the next `count` opens fail, as when the network is down.
    func failOpens(_ count: Int) {
        state.withLock { $0.failuresLeft = count }
    }

    func open(_ url: URL) async throws -> any GatewaySocket {
        let opened = state.withLock { state -> (ScriptedSocket, [Waiter])? in
            if state.failuresLeft > 0 {
                state.failuresLeft -= 1
                return nil
            }
            let socket = ScriptedSocket(index: state.sockets.count)
            state.sockets.append(socket)
            let count = state.sockets.count
            let ready = state.waiters.filter { $0.index < count }
            state.waiters.removeAll { $0.index < count }
            return (socket, ready)
        }
        guard let (socket, ready) = opened else {
            throw GatewaySocketClosed(code: GatewaySocketClosed.abnormalClosure, reason: "network down")
        }
        for waiter in ready {
            waiter.continuation.resume(returning: state.withLock { $0.sockets[waiter.index] })
        }
        return socket
    }

    /// The socket the client opened `index`th, counting from 0, once it opens.
    func socket(_ index: Int) async -> ScriptedSocket {
        await withCheckedContinuation { (continuation: CheckedContinuation<ScriptedSocket, Never>) in
            let socket = state.withLock { state -> ScriptedSocket? in
                if index < state.sockets.count {
                    return state.sockets[index]
                }
                state.waiters.append(Waiter(index: index, continuation: continuation))
                return nil
            }
            if let socket {
                continuation.resume(returning: socket)
            }
        }
    }
}

/// One scripted WebSocket.
final class ScriptedSocket: GatewaySocket, Sendable {
    private struct SentWaiter {
        let index: Int
        let continuation: CheckedContinuation<String, Never>
    }

    private struct State {
        var inbox: [String] = []
        var receiver: CheckedContinuation<String, any Error>?
        /// Set once either side closes.
        var closed: GatewaySocketClosed?
        /// Set when the client closes.
        var clientClose: GatewaySocketClosed?
        var closeWaiters: [CheckedContinuation<GatewaySocketClosed, Never>] = []
        var sent: [String] = []
        var sentWaiters: [SentWaiter] = []
        /// How many sent frames `nextSent()` has returned.
        var readCount = 0
    }

    let index: Int
    private let state = Mutex(State())

    init(index: Int) {
        self.index = index
    }

    // MARK: The client's side

    func send(_ text: String) async throws {
        let ready = try state.withLock { state -> [SentWaiter] in
            if let closed = state.closed {
                throw closed
            }
            state.sent.append(text)
            let count = state.sent.count
            let ready = state.sentWaiters.filter { $0.index < count }
            state.sentWaiters.removeAll { $0.index < count }
            return ready
        }
        for waiter in ready {
            waiter.continuation.resume(returning: state.withLock { $0.sent[waiter.index] })
        }
    }

    func receive() async throws -> String {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, any Error>) in
            enum Next { case frame(String), closed(GatewaySocketClosed), wait }
            let next = state.withLock { state -> Next in
                if !state.inbox.isEmpty {
                    return .frame(state.inbox.removeFirst())
                }
                if let closed = state.closed {
                    return .closed(closed)
                }
                state.receiver = continuation
                return .wait
            }
            switch next {
            case let .frame(text):
                continuation.resume(returning: text)
            case let .closed(closed):
                continuation.resume(throwing: closed)
            case .wait:
                break
            }
        }
    }

    private typealias Receiver = CheckedContinuation<String, any Error>
    private typealias CloseWaiter = CheckedContinuation<GatewaySocketClosed, Never>

    func close(code: Int, reason: String) async {
        let closed = GatewaySocketClosed(code: code, reason: reason)
        let taken = state.withLock { state -> (Receiver?, [CloseWaiter])? in
            guard state.clientClose == nil else { return nil }
            state.clientClose = closed
            if state.closed == nil {
                state.closed = closed
            }
            let receiver = state.receiver
            state.receiver = nil
            let waiters = state.closeWaiters
            state.closeWaiters = []
            return (receiver, waiters)
        }
        guard let (receiver, waiters) = taken else { return }
        receiver?.resume(throwing: closed)
        for waiter in waiters {
            waiter.resume(returning: closed)
        }
    }

    // MARK: The test's side

    /// Delivers one frame to the client.
    func deliver(_ text: String) {
        let receiver = state.withLock { state -> CheckedContinuation<String, any Error>? in
            guard state.closed == nil else { return nil }
            if let receiver = state.receiver {
                state.receiver = nil
                return receiver
            }
            state.inbox.append(text)
            return nil
        }
        receiver?.resume(returning: text)
    }

    /// Closes from the gateway's side: the client's `receive()` throws this close.
    func serverClose(code: Int, reason: String) {
        let closed = GatewaySocketClosed(code: code, reason: reason)
        let receiver = state.withLock { state -> CheckedContinuation<String, any Error>? in
            guard state.closed == nil else { return nil }
            state.closed = closed
            state.inbox = []
            let receiver = state.receiver
            state.receiver = nil
            return receiver
        }
        receiver?.resume(throwing: closed)
    }

    /// A network drop: no close frame.
    func drop() {
        serverClose(code: GatewaySocketClosed.abnormalClosure, reason: "")
    }

    /// The next frame the client sent that `nextSent()` hasn't returned yet.
    func nextSent() async -> String {
        let index = state.withLock { state in
            state.readCount += 1
            return state.readCount - 1
        }
        return await withCheckedContinuation { (continuation: CheckedContinuation<String, Never>) in
            let text = state.withLock { state -> String? in
                if index < state.sent.count {
                    return state.sent[index]
                }
                state.sentWaiters.append(SentWaiter(index: index, continuation: continuation))
                return nil
            }
            if let text {
                continuation.resume(returning: text)
            }
        }
    }

    /// The next request the client sent, parsed.
    func nextRequest() async throws -> SentRequest {
        try SentRequest(await nextSent())
    }

    /// Every frame the client has sent so far.
    var sent: [String] {
        state.withLock { $0.sent }
    }

    /// How the client closed this socket, once it does.
    func clientClosed() async -> GatewaySocketClosed {
        await withCheckedContinuation { (continuation: CheckedContinuation<GatewaySocketClosed, Never>) in
            let closed = state.withLock { state -> GatewaySocketClosed? in
                if let close = state.clientClose {
                    return close
                }
                state.closeWaiters.append(continuation)
                return nil
            }
            if let closed {
                continuation.resume(returning: closed)
            }
        }
    }

    /// How the client closed this socket, if it has.
    var clientClose: GatewaySocketClosed? {
        state.withLock { $0.clientClose }
    }
}

/// A request frame the client sent.
struct SentRequest {
    let id: String
    let method: String
    let params: JSONValue

    init(_ text: String) throws {
        let frame = try JSONValue.parse(Data(text.utf8))
        guard frame["type"]?.string == "req",
              let id = frame["id"]?.string,
              let method = frame["method"]?.string,
              let params = frame["params"]
        else {
            throw ScriptError.notARequest(text)
        }
        self.id = id
        self.method = method
        self.params = params
    }
}

enum ScriptError: Error {
    case notARequest(String)
    case missingFixture(String)
}
