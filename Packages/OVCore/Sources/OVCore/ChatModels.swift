// OpenVision OC - ChatModels.swift
// chat.send, chat.abort, chat.history and the chat event stream, protocol v4 (docs/fork/PLAN.md
// section 6). Shapes follow OpenClaw 2026.11.3, packages/gateway-protocol/src/schema/logs-chat.ts
// and src/gateway/chat-inflight-snapshot.ts. Message text is read the way OpenClawKit's
// GatewayLiveTextProjection.swift and the gateway client's run-recovery-text.ts read it (MIT; see
// THIRD_PARTY_NOTICES.md).

import Foundation

/// `chat.send` params. Nil fields are left out.
public struct ChatSendParams: Encodable, Sendable, Equatable {
    public var sessionKey: String
    public var message: String
    /// One per utterance. A retry after a lost acknowledgement sends the same key, so the gateway
    /// never runs the request twice; the gateway also uses it as the run id.
    public var idempotencyKey: String
    public var attachments: [ChatAttachment]?
    public var fastMode: ChatFastMode?
    public var queueMode: ChatQueueMode?

    public init(
        sessionKey: String,
        message: String,
        idempotencyKey: String,
        attachments: [ChatAttachment]? = nil,
        fastMode: ChatFastMode? = nil,
        queueMode: ChatQueueMode? = nil
    ) {
        self.sessionKey = sessionKey
        self.message = message
        self.idempotencyKey = idempotencyKey
        self.attachments = attachments
        self.fastMode = fastMode
        self.queueMode = queueMode
    }
}

/// A `chat.send` attachment: `{type, mimeType, content, width, height}`.
public struct ChatAttachment: Encodable, Sendable, Equatable {
    public let type: String
    public let mimeType: String
    /// The file as standard base64, with padding.
    public let content: String
    public let width: Int
    public let height: Int

    /// A JPEG photo. Check it against `policy.attachments.maxImageBytes` before sending.
    public static func jpeg(_ data: Data, width: Int, height: Int) -> ChatAttachment {
        ChatAttachment(
            type: "image",
            mimeType: "image/jpeg",
            content: data.base64EncodedString(),
            width: width,
            height: height
        )
    }
}

/// `fastMode`: `true`, `false`, `"auto"` or `"ultrafast"` on the wire.
public enum ChatFastMode: Sendable, Equatable, Encodable {
    case enabled
    case disabled
    case auto
    case ultrafast

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .enabled: try container.encode(true)
        case .disabled: try container.encode(false)
        case .auto: try container.encode("auto")
        case .ultrafast: try container.encode("ultrafast")
        }
    }
}

/// `queueMode`: how a send joins a run that is still going. `interrupt` steers it.
public enum ChatQueueMode: String, Sendable, Equatable, Encodable {
    case steer
    case followup
    case collect
    case interrupt
}

/// `chat.send`'s reply.
public struct ChatSendAck: Decodable, Sendable, Equatable {
    public let runId: String
    /// `started` for a new run; `in_flight` or `ok` when the gateway already had this key.
    public let status: String
}

/// `chat.send`'s answer. A message that is only a stop word ("stop", "please stop") isn't a turn:
/// the gateway aborts the session's runs and answers as `chat.abort` does, with no run of its own
/// (docs/fork/DECISIONS.md 53).
public enum ChatSendReply: Decodable, Sendable, Equatable {
    /// The turn was taken, or was already taken under its idempotency key.
    case accepted(ChatSendAck)
    /// The message was a stop command.
    case stopped(ChatAbortResult)

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if container.contains(.runId) {
            self = try .accepted(ChatSendAck(from: decoder))
        } else {
            self = try .stopped(ChatAbortResult(from: decoder))
        }
    }

    public var ack: ChatSendAck? {
        if case let .accepted(ack) = self { ack } else { nil }
    }

    public var stopResult: ChatAbortResult? {
        if case let .stopped(result) = self { result } else { nil }
    }

    private enum CodingKeys: String, CodingKey {
        case runId
    }
}

/// `chat.abort` params: the session's active run, or the run named.
public struct ChatAbortParams: Encodable, Sendable, Equatable {
    public var sessionKey: String
    public var runId: String?

    public init(sessionKey: String, runId: String? = nil) {
        self.sessionKey = sessionKey
        self.runId = runId
    }
}

/// `chat.abort`'s reply.
public struct ChatAbortResult: Decodable, Sendable, Equatable {
    public let isOk: Bool
    public let aborted: Bool
    public let runIds: [String]

    private enum CodingKeys: String, CodingKey {
        case isOk = "ok"
        case aborted
        case runIds
    }
}

/// `chat.history` params.
public struct ChatHistoryParams: Encodable, Sendable, Equatable {
    public var sessionKey: String
    public var limit: Int?

    public init(sessionKey: String, limit: Int? = nil) {
        self.sessionKey = sessionKey
        self.limit = limit
    }
}

/// `chat.history`'s reply: recent messages, and the run still streaming, if any.
public struct ChatHistoryPage: Decodable, Sendable, Equatable {
    public let sessionKey: String?
    public let sessionId: String?
    /// The messages that could be read; anything else in the list is skipped.
    public let messages: [ChatMessage]
    /// Adopt this after a reconnect to keep speaking a reply the drop interrupted.
    public let inFlightRun: ChatInFlightRun?

    private enum CodingKeys: String, CodingKey {
        case sessionKey
        case sessionId
        case messages
        case inFlightRun
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionKey = try container.decodeIfPresent(String.self, forKey: .sessionKey)
        sessionId = try container.decodeIfPresent(String.self, forKey: .sessionId)
        let lenient = try? container.decodeIfPresent([LenientChatMessage].self, forKey: .messages)
        messages = lenient?.compactMap(\.message) ?? []
        inFlightRun = try container.decodeIfPresent(ChatInFlightRun.self, forKey: .inFlightRun)
    }
}

/// A run that was still streaming when `chat.history` answered.
public struct ChatInFlightRun: Codable, Sendable, Equatable {
    public let runId: String
    /// The reply's text so far.
    public let text: String
    /// Unix milliseconds.
    public let startedAt: Int64?
    /// True when only `sessions.abort` can stop the run, not `chat.abort` with its run id.
    public let sessionAbortable: Bool?

    public init(runId: String, text: String, startedAt: Int64? = nil, sessionAbortable: Bool? = nil) {
        self.runId = runId
        self.text = text
        self.startedAt = startedAt
        self.sessionAbortable = sessionAbortable
    }
}

/// A message's role and its text: text parts joined with a newline, other parts left out.
///
/// Messages from `chat.history` also carry the gateway's `__openclaw` metadata, which finds the
/// reply of a run that ended while the socket was down.
public struct ChatMessage: Sendable, Equatable {
    public let role: String?
    public let text: String
    /// The run that wrote it: `__openclaw.runId`.
    public let runId: String?
    /// The gateway's id for it: `__openclaw.id`.
    public let messageId: String?
    /// True when `chat.history` cut it short or replaced it with a placeholder:
    /// `__openclaw.truncated`.
    public let isTruncated: Bool
    /// True for a streamed segment the gateway kept as a fallback, which isn't part of the reply:
    /// `openclawStreamFallback.source` is `segment`.
    public let isStreamSegment: Bool

    public init(
        role: String?,
        text: String,
        runId: String? = nil,
        messageId: String? = nil,
        isTruncated: Bool = false,
        isStreamSegment: Bool = false
    ) {
        self.role = role
        self.text = text
        self.runId = runId
        self.messageId = messageId
        self.isTruncated = isTruncated
        self.isStreamSegment = isStreamSegment
    }
}

/// One `chat` event's payload.
public struct ChatEvent: Decodable, Sendable, Equatable {
    /// What the event says, by its `state`.
    public enum Kind: Sendable, Equatable {
        /// A working status, such as `starting_model`. No text.
        case status
        /// More text. `snapshot`, when present, is the whole message so far, `text` included.
        case delta(text: String, replace: Bool, snapshot: ChatMessage?)
        case final(ChatMessage?)
        case aborted(ChatMessage?)
        case error(errorMessage: String?)
        /// A state this app doesn't know.
        case unknown(state: String)
    }

    public let runId: String
    public let sessionKey: String
    /// The run's own event counter.
    public let seq: Int?
    public let kind: Kind

    public init(runId: String, sessionKey: String, seq: Int? = nil, kind: Kind) {
        self.runId = runId
        self.sessionKey = sessionKey
        self.seq = seq
        self.kind = kind
    }

    private enum CodingKeys: String, CodingKey {
        case runId
        case sessionKey
        case seq
        case state
        case message
        case deltaText
        case replace
        case errorMessage
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        runId = try container.decode(String.self, forKey: .runId)
        sessionKey = try container.decode(String.self, forKey: .sessionKey)
        seq = try? container.decodeIfPresent(Int.self, forKey: .seq)
        let state = try container.decode(String.self, forKey: .state)
        let message = (try? container.decodeIfPresent(LenientChatMessage.self, forKey: .message))?.message
        switch state {
        case "status":
            kind = .status
        case "delta":
            let text = (try? container.decodeIfPresent(String.self, forKey: .deltaText)) ?? ""
            let replace = (try? container.decodeIfPresent(Bool.self, forKey: .replace)) == true
            kind = .delta(text: text, replace: replace, snapshot: message)
        case "final":
            kind = .final(message)
        case "aborted":
            kind = .aborted(message)
        case "error":
            kind = .error(errorMessage: try? container.decodeIfPresent(String.self, forKey: .errorMessage))
        default:
            kind = .unknown(state: state)
        }
    }
}

/// Reads a `message` the way the reference clients do: a string, or an object whose `content` is
/// a string or a list of parts, where bare strings and parts typed `text`, `output_text` or
/// `input_text` (or untyped) count. Any other value isn't a message, and reads as nil.
struct LenientChatMessage: Decodable {
    let message: ChatMessage?

    private enum CodingKeys: String, CodingKey {
        case role
        case content
        case text
        case metadata = "__openclaw"
        case streamFallback = "openclawStreamFallback"
    }

    init(from decoder: any Decoder) throws {
        if let text = try? decoder.singleValueContainer().decode(String.self) {
            message = ChatMessage(role: nil, text: text)
            return
        }
        guard let container = try? decoder.container(keyedBy: CodingKeys.self) else {
            message = nil
            return
        }
        let role = try? container.decodeIfPresent(String.self, forKey: .role)
        let text: String
        if let content = try? container.decode(String.self, forKey: .content) {
            text = content
        } else if let parts = try? container.decode([LenientTextPart].self, forKey: .content) {
            text = parts.compactMap(\.text).joined(separator: "\n")
        } else {
            text = (try? container.decodeIfPresent(String.self, forKey: .text)) ?? ""
        }
        let metadata = try? container.decodeIfPresent(LenientMessageMetadata.self, forKey: .metadata)
        let fallback = try? container.decodeIfPresent(LenientMessageMetadata.self, forKey: .streamFallback)
        message = ChatMessage(
            role: role,
            text: text,
            runId: metadata?.runId,
            messageId: metadata?.id,
            isTruncated: metadata?.truncated ?? false,
            isStreamSegment: fallback?.source == "segment"
        )
    }
}

/// The fields read from a message's `__openclaw` and `openclawStreamFallback` objects. Each reads
/// as nil when it's missing or of another type.
private struct LenientMessageMetadata: Decodable {
    let runId: String?
    let id: String?
    let truncated: Bool?
    let source: String?

    private enum CodingKeys: String, CodingKey {
        case runId
        case id
        case truncated
        case source
    }

    init(from decoder: any Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        runId = try? container?.decodeIfPresent(String.self, forKey: .runId)
        id = try? container?.decodeIfPresent(String.self, forKey: .id)
        truncated = try? container?.decodeIfPresent(Bool.self, forKey: .truncated)
        source = try? container?.decodeIfPresent(String.self, forKey: .source)
    }
}

/// One part of a message's content: its text, or nil when it isn't a text part.
private struct LenientTextPart: Decodable {
    private static let textTypes: Set<String> = ["text", "output_text", "input_text"]

    let text: String?

    private enum CodingKeys: String, CodingKey {
        case type
        case text
    }

    init(from decoder: any Decoder) throws {
        if let string = try? decoder.singleValueContainer().decode(String.self) {
            text = string
            return
        }
        guard let container = try? decoder.container(keyedBy: CodingKeys.self) else {
            text = nil
            return
        }
        let type = try? container.decodeIfPresent(String.self, forKey: .type)
        if let type, !Self.textTypes.contains(type) {
            text = nil
        } else {
            text = try? container.decodeIfPresent(String.self, forKey: .text)
        }
    }
}
