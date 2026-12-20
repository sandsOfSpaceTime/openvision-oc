// OpenVision OC - GatewayFrames.swift
// The gateway's three frame types, protocol v4 (docs/fork/PLAN.md section 6): `req` from the
// client, `res` and `event` from the gateway. Shapes follow OpenClaw 2026.11.3,
// packages/gateway-protocol/src/schema/frames.ts (MIT; see THIRD_PARTY_NOTICES.md).

import Foundation

/// The methods the app calls.
public enum GatewayMethod {
    public static let connect = "connect"
    public static let chatSend = "chat.send"
    public static let chatAbort = "chat.abort"
    public static let chatHistory = "chat.history"
    public static let chatMessageGet = "chat.message.get"
    public static let sessionsMessagesSubscribe = "sessions.messages.subscribe"
}

/// The events the app reads.
public enum GatewayEventName {
    public static let connectChallenge = "connect.challenge"
    public static let chat = "chat"
    public static let tick = "tick"
    /// A message added to a subscribed session (`sessions.messages.subscribe`).
    public static let sessionMessage = "session.message"
    /// A subscribed session changed; with `phase: "message"` and no `messageId`, its history must be
    /// read again.
    public static let sessionsChanged = "sessions.changed"
}

/// A request: `{type: "req", id, method, params}`.
public struct RequestFrame<Params: Encodable & Sendable>: Encodable, Sendable {
    public let id: String
    public let method: String
    public let params: Params

    public init(id: String, method: String, params: Params) {
        self.id = id
        self.method = method
        self.params = params
    }

    private enum CodingKeys: String, CodingKey {
        case type
        case id
        case method
        case params
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode("req", forKey: .type)
        try container.encode(id, forKey: .id)
        try container.encode(method, forKey: .method)
        try container.encode(params, forKey: .params)
    }
}

/// The fields that route an incoming frame. Decode this first, then the frame its type names.
public struct FrameHeader: Decodable, Sendable, Equatable {
    /// `res` or `event`.
    public let type: String
    /// A reply's request id.
    public let id: String?
    /// An event's name.
    public let event: String?
}

/// A reply: `{type: "res", id, ok, payload?, error?}`.
public struct ResponseFrame<Payload: Decodable & Sendable>: Decodable, Sendable {
    public let id: String
    public let isOk: Bool
    public let payload: Payload?
    public let error: GatewayErrorShape?

    private enum CodingKeys: String, CodingKey {
        case id
        case isOk = "ok"
        case payload
        case error
    }
}

/// An event: `{type: "event", event, payload?, seq?}`.
public struct EventFrame<Payload: Decodable & Sendable>: Decodable, Sendable {
    public let event: String
    public let payload: Payload?
    /// The connection's event counter, when the gateway sends one.
    public let seq: Int?
}

/// JSON settings for frames.
public enum GatewayJSON {
    /// Sorted keys, for stable output, and unescaped slashes, so base64 attachments stay small.
    public static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    public static func decoder() -> JSONDecoder {
        JSONDecoder()
    }
}
