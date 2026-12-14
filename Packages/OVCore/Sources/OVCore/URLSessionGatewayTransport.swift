// OpenVision OC - URLSessionGatewayTransport.swift
// GatewayTransport over URLSessionWebSocketTask, for the app (session 2.3). The 16 MiB message
// limit is OpenClawKit's (GatewayWebSocketTransport.swift, OpenClaw 2026.11.3, MIT; see
// THIRD_PARTY_NOTICES.md). It uses only the completion-handler calls both Foundations share, so it
// also compiles on Linux, where it can't connect: swift:6.3.3-noble's libcurl has no WebSocket
// support (docs/fork/DECISIONS.md 41). The gateway's pings are answered by URLSession itself.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Opens gateway sockets with `URLSessionWebSocketTask`.
public final class URLSessionGatewayTransport: GatewayTransport, @unchecked Sendable {
    /// The largest message a socket accepts, as OpenClawKit sets it.
    public static let maximumMessageSize = 16 * 1024 * 1024

    // URLSession is thread-safe and this reference never changes, but the two Foundations
    // disagree on its Sendable conformance; hence @unchecked.
    private let session: URLSession

    public init(configuration: URLSessionConfiguration = .default) {
        session = URLSession(configuration: configuration)
    }

    public func open(_ url: URL) async throws -> any GatewaySocket {
        let task = session.webSocketTask(with: url)
        task.maximumMessageSize = Self.maximumMessageSize
        task.resume()
        return URLSessionGatewaySocket(task: task)
    }
}

/// One `URLSessionWebSocketTask`.
final class URLSessionGatewaySocket: GatewaySocket, @unchecked Sendable {
    /// What one `receive` produced, in a form that crosses tasks on both Foundations.
    private enum Received: Sendable {
        case text(String)
        case other
        case failed
    }

    // The task is thread-safe and never replaced; the Foundations disagree on its Sendable
    // conformance, hence @unchecked.
    private let task: URLSessionWebSocketTask

    init(task: URLSessionWebSocketTask) {
        self.task = task
    }

    func send(_ text: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            task.send(.string(text)) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    func receive() async throws -> String {
        while true {
            switch await receiveOnce() {
            case let .text(text):
                return text
            case .other:
                continue
            case .failed:
                throw closed()
            }
        }
    }

    func close(code: Int, reason: String) async {
        let closeCode = URLSessionWebSocketTask.CloseCode(rawValue: code) ?? .goingAway
        task.cancel(with: closeCode, reason: Data(reason.utf8))
    }

    private func receiveOnce() async -> Received {
        await withCheckedContinuation { (continuation: CheckedContinuation<Received, Never>) in
            task.receive { result in
                guard case let .success(message) = result else {
                    continuation.resume(returning: .failed)
                    return
                }
                if case let .string(text) = message {
                    continuation.resume(returning: .text(text))
                } else if case let .data(data) = message, let text = String(bytes: data, encoding: .utf8) {
                    continuation.resume(returning: .text(text))
                } else {
                    continuation.resume(returning: .other)
                }
            }
        }
    }

    private func closed() -> GatewaySocketClosed {
        Self.closed(code: task.closeCode.rawValue, reason: task.closeReason, response: task.response)
    }

    /// The close a task saw. Without a close frame it's 1006, with the HTTP status when the answer
    /// to the upgrade wasn't 101.
    static func closed(code: Int, reason: Data?, response: URLResponse?) -> GatewaySocketClosed {
        guard code == 0 else {
            return GatewaySocketClosed(code: code, reason: reason.flatMap { String(bytes: $0, encoding: .utf8) } ?? "")
        }
        if let status = (response as? HTTPURLResponse)?.statusCode, status != 101 {
            return .upgradeRefused(status: status)
        }
        return GatewaySocketClosed(code: GatewaySocketClosed.abnormalClosure, reason: "")
    }
}
