// OpenVision OC - GatewayTransport.swift
// The socket the gateway client talks through (docs/fork/PLAN.md section 6). It is small on
// purpose: the app's URLSession transport, the probe's swift-nio transport and the tests' scripted
// transport all implement it. Shaped after OpenClaw 2026.11.3's
// packages/gateway-client/src/protocol-client-contract.ts and OpenClawKit's
// GatewayWebSocketTransport.swift (MIT; see THIRD_PARTY_NOTICES.md).

import Foundation

/// Opens WebSockets to the gateway.
public protocol GatewayTransport: Sendable {
    /// Opens a WebSocket to `url`. Throws when it can't be opened.
    func open(_ url: URL) async throws -> any GatewaySocket
}

/// One open WebSocket. Text frames only: the gateway speaks JSON text.
public protocol GatewaySocket: Sendable {
    /// Sends one text frame.
    func send(_ text: String) async throws
    /// The next text frame. Throws `GatewaySocketClosed` once the socket has closed. One task
    /// calls it at a time.
    func receive() async throws -> String
    /// Closes the socket with `code` and `reason`. A pending `receive()` then throws.
    func close(code: Int, reason: String) async
}

/// How a socket closed: the WebSocket close code and reason.
public struct GatewaySocketClosed: Error, Sendable, Equatable {
    /// A socket that dropped without a close frame.
    public static let abnormalClosure = 1006

    public let code: Int
    public let reason: String

    public init(code: Int, reason: String) {
        self.code = code
        self.reason = reason
    }

    /// The WebSocket upgrade was answered with this HTTP status instead of 101, so no socket
    /// opened: 403 from a gateway that doesn't trust the proxy before it, 502 from a proxy whose
    /// gateway isn't running.
    public static func upgradeRefused(status: Int) -> GatewaySocketClosed {
        GatewaySocketClosed(code: abnormalClosure, reason: "HTTP \(status)")
    }

    /// The HTTP status that refused the upgrade, if that is how the connect failed.
    public var refusedStatus: Int? {
        guard code == Self.abnormalClosure, reason.hasPrefix("HTTP ") else { return nil }
        return Int(reason.dropFirst("HTTP ".count))
    }
}

/// The close codes the client sends, as OpenClaw's reference client sends them.
public enum GatewayCloseCode {
    /// `stop()`.
    public static let normal = 1000
    /// No challenge in time, or a challenge without a nonce.
    public static let policyViolation = 1008
    /// The link is dead: no hello-ok in time, a missed tick, or a gap in the event sequence.
    public static let reconnect = 4000
}
