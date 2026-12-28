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
    public var workContext: ChatWorkContext?

    public init(
        sessionKey: String,
        message: String,
        idempotencyKey: String,
        attachments: [ChatAttachment]? = nil,
        fastMode: ChatFastMode? = nil,
        queueMode: ChatQueueMode? = nil,
        workContext: ChatWorkContext? = nil
    ) {
        self.sessionKey = sessionKey
        self.message = message
        self.idempotencyKey = idempotencyKey
        self.attachments = attachments
        self.fastMode = fastMode
        self.queueMode = queueMode
        self.workContext = workContext
    }
}

/// `workContext`: where a message was written. The gateway adds it to the message the model sees, and
/// keeps showing only your text (docs/fork/DECISIONS.md 116; src/chat/work-context.ts).
public struct ChatWorkContext: Encodable, Sendable, Equatable {
    public let page: String
    public let detail: [String: String]

    /// The app's Chat, which shows Markdown.
    public static let typedChat = ChatWorkContext(page: "OpenVision Chat", detail: ["display": "Markdown"])

    /// The context for a message typed in Chat. Nil for a command: the gateway refuses a context on
    /// messages that start with "/" or "!", and on stop words (chat-send-request.ts).
    public static func forTyped(_ message: String) -> ChatWorkContext? {
        let text = message.trimmingEdges()
        guard !text.hasPrefix("/"), !text.hasPrefix("!"), !StopCommand.isStopCommand(text) else { return nil }
        return typedChat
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
    /// How many of the newest messages to skip: a page's `nextOffset` reads the page before it.
    public var offset: Int?
    /// The most characters of each message; the gateway's default is 8,000.
    public var maxChars: Int?

    public init(sessionKey: String, limit: Int? = nil, offset: Int? = nil, maxChars: Int? = nil) {
        self.sessionKey = sessionKey
        self.limit = limit
        self.offset = offset
        self.maxChars = maxChars
    }
}

/// `chat.message.get` params: one stored message, by its `__openclaw.id`.
public struct ChatMessageGetParams: Encodable, Sendable, Equatable {
    public var sessionKey: String
    public var messageId: String
    /// The most characters of each field. Left out, the gateway allows up to 1,000,000.
    public var maxChars: Int?

    public init(sessionKey: String, messageId: String, maxChars: Int? = nil) {
        self.sessionKey = sessionKey
        self.messageId = messageId
        self.maxChars = maxChars
    }
}

/// `chat.message.get`'s reply: the message whole, or why it isn't available (`not_found`,
/// `oversized` or `not_visible`).
public struct ChatMessageGetResult: Decodable, Sendable, Equatable {
    public let isOk: Bool
    public let message: ChatMessage?
    public let unavailableReason: String?

    private enum CodingKeys: String, CodingKey {
        case isOk = "ok"
        case message
        case unavailableReason
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isOk = try container.decode(Bool.self, forKey: .isOk)
        message = (try? container.decodeIfPresent(LenientChatMessage.self, forKey: .message))?.message
        unavailableReason = try? container.decodeIfPresent(String.self, forKey: .unavailableReason)
    }
}

/// `sessions.messages.subscribe` params. `mode` is never sent: `narration` would bring digests in
/// place of whole messages.
public struct SessionsMessagesSubscribeParams: Encodable, Sendable, Equatable {
    /// The session key.
    public var key: String
    /// The connection's own name for this subscription, so a renewal replaces it.
    public var subscriptionId: String?

    public init(key: String, subscriptionId: String? = nil) {
        self.key = key
        self.subscriptionId = subscriptionId
    }
}

/// A reply whose payload isn't read.
public struct GatewayIgnoredPayload: Decodable, Sendable, Equatable {
    public init() {}

    public init(from decoder: any Decoder) throws {}
}

/// `chat.history`'s reply: recent messages, and the run still streaming, if any.
public struct ChatHistoryPage: Decodable, Sendable, Equatable {
    public let sessionKey: String?
    public let sessionId: String?
    /// The messages that could be read; anything else in the list is skipped.
    public let messages: [ChatMessage]
    /// Adopt this after a reconnect to keep speaking a reply the drop interrupted.
    public let inFlightRun: ChatInFlightRun?
    /// True when older messages are left: read them with `offset: nextOffset`.
    public let hasMore: Bool
    public let nextOffset: Int?

    private enum CodingKeys: String, CodingKey {
        case sessionKey
        case sessionId
        case messages
        case inFlightRun
        case hasMore
        case nextOffset
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionKey = try container.decodeIfPresent(String.self, forKey: .sessionKey)
        sessionId = try container.decodeIfPresent(String.self, forKey: .sessionId)
        let lenient = try? container.decodeIfPresent([LenientChatMessage].self, forKey: .messages)
        messages = lenient?.compactMap(\.message) ?? []
        inFlightRun = try container.decodeIfPresent(ChatInFlightRun.self, forKey: .inFlightRun)
        hasMore = (try? container.decodeIfPresent(Bool.self, forKey: .hasMore)) == true
        nextOffset = try? container.decodeIfPresent(Int.self, forKey: .nextOffset)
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

/// A message's role and its text: text parts joined with a newline, other parts left out. Your own
/// messages leave out the tag of a spoken request (docs/fork/DECISIONS.md 105).
///
/// Messages from `chat.history`, `chat.message.get` and `session.message` also carry the
/// gateway's `__openclaw` metadata, which finds a run's reply after a drop and tells which
/// messages Chat has shown.
public struct ChatMessage: Sendable, Equatable {
    public let role: String?
    public let text: String
    /// The text of its `text` or `content`, `openclawDisplayContent` aside. It differs from `text`
    /// only when a display list was read: a live final's display list is the live bubble's tail,
    /// which the gateway empties once it has published the message, while `content` holds the
    /// whole reply (docs/fork/DECISIONS.md 98).
    public let contentText: String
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
    /// Its place in the session's transcript: `__openclaw.seq`.
    public let seq: Int?
    /// `__openclaw.idempotencyKey`. A turn's own message has `<run id>:user`.
    public let idempotencyKey: String?
    /// What it was made of, for the log; nil for a message that wasn't decoded from a frame.
    public let shape: ChatMessageShape?

    /// Two messages are equal when they say the same thing; the shape, kept only for the log, is
    /// left out.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.role == rhs.role && lhs.text == rhs.text && lhs.contentText == rhs.contentText
            && lhs.runId == rhs.runId && lhs.messageId == rhs.messageId
            && lhs.isTruncated == rhs.isTruncated && lhs.isStreamSegment == rhs.isStreamSegment
            && lhs.seq == rhs.seq && lhs.idempotencyKey == rhs.idempotencyKey
    }

    public init(
        role: String?,
        text: String,
        contentText: String? = nil,
        runId: String? = nil,
        messageId: String? = nil,
        isTruncated: Bool = false,
        isStreamSegment: Bool = false,
        seq: Int? = nil,
        idempotencyKey: String? = nil,
        shape: ChatMessageShape? = nil
    ) {
        self.role = role
        let isYours = role == "user"
        self.text = isYours ? SpokenRequest.untagged(text) : text
        self.contentText = isYours ? SpokenRequest.untagged(contentText ?? text) : contentText ?? text
        self.runId = runId
        self.messageId = messageId
        self.isTruncated = isTruncated
        self.isStreamSegment = isStreamSegment
        self.seq = seq
        self.idempotencyKey = idempotencyKey
        self.shape = shape
    }

    /// True for an assistant message of run `runId` that is part of its reply, as
    /// run-recovery-text.ts matches them.
    public func isReply(of runId: String) -> Bool {
        role == "assistant" && !isStreamSegment && self.runId == runId
    }

    /// True for the turn's own message: the user message whose idempotency key is `<run id>:user`.
    public func isTurn(of runId: String) -> Bool {
        role == "user" && idempotencyKey == runId + ":user"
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

/// Reads a `message` the way OpenClaw's own readers do (docs/fork/DECISIONS.md 93): a string, or
/// an object read from `openclawDisplayContent` when it's a list (what the Control UI shows, even
/// when it's explicitly empty), else its `text` string, else its `content`, a string or a list of
/// parts. Bare strings and parts typed `text`, `output_text` or `input_text` (or untyped) count.
/// `contentText` is read the same way without the display list. Any other value isn't a message,
/// and reads as nil. Ported from OpenClaw 2026.11.3's
/// src/shared/assistant-display-content.ts and run-recovery-text.ts (MIT; see
/// THIRD_PARTY_NOTICES.md).
struct LenientChatMessage: Decodable {
    let message: ChatMessage?

    private enum CodingKeys: String, CodingKey {
        case role
        case content
        case text
        case displayContent = "openclawDisplayContent"
        case metadata = "__openclaw"
        case streamFallback = "openclawStreamFallback"
    }

    init(from decoder: any Decoder) throws {
        if let text = try? decoder.singleValueContainer().decode(String.self) {
            let shape = ChatMessageShape(
                role: nil,
                source: .string,
                content: .string(length: text.count),
                display: .missing,
                isTruncated: false
            )
            message = ChatMessage(role: nil, text: text, shape: shape)
            return
        }
        guard let container = try? decoder.container(keyedBy: CodingKeys.self) else {
            message = nil
            return
        }
        let role = try? container.decodeIfPresent(String.self, forKey: .role)
        let content = LenientParts(container, key: .content)
        let display = LenientParts(container, key: .displayContent)
        let textField = try? container.decodeIfPresent(String.self, forKey: .text)
        let contentText: String
        let contentSource: ChatMessageShape.Source
        if let textField {
            contentText = textField
            contentSource = .text
        } else if case let .string(string) = content {
            contentText = string
            contentSource = .content
        } else if case let .parts(parts) = content {
            contentText = LenientParts.text(of: parts)
            contentSource = .content
        } else {
            contentText = ""
            contentSource = .none
        }
        let text: String
        let source: ChatMessageShape.Source
        if case let .parts(parts) = display {
            text = LenientParts.text(of: parts)
            source = .displayContent
        } else {
            text = contentText
            source = contentSource
        }
        let metadata = try? container.decodeIfPresent(LenientMessageMetadata.self, forKey: .metadata)
        let fallback = try? container.decodeIfPresent(LenientMessageMetadata.self, forKey: .streamFallback)
        let isTruncated = metadata?.truncated ?? false
        message = ChatMessage(
            role: role,
            text: text,
            contentText: contentText,
            runId: metadata?.runId,
            messageId: metadata?.id,
            isTruncated: isTruncated,
            isStreamSegment: fallback?.source == "segment",
            seq: metadata?.seq,
            idempotencyKey: metadata?.idempotencyKey,
            shape: ChatMessageShape(
                role: role,
                source: source,
                content: content.shape,
                display: display.shape,
                isTruncated: isTruncated
            )
        )
    }
}

/// `content` or `openclawDisplayContent`: missing, a string, a list of parts, or something else.
private enum LenientParts {
    case missing
    case string(String)
    case parts([LenientPart])
    case other

    init<Key: CodingKey>(_ container: KeyedDecodingContainer<Key>, key: Key) {
        if !container.contains(key) || (try? container.decodeNil(forKey: key)) == true {
            self = .missing
        } else if let string = try? container.decode(String.self, forKey: key) {
            self = .string(string)
        } else if let parts = try? container.decode([LenientPart].self, forKey: key) {
            self = .parts(parts)
        } else {
            self = .other
        }
    }

    /// The text parts, joined with a newline.
    static func text(of parts: [LenientPart]) -> String {
        parts.compactMap(\.text).joined(separator: "\n")
    }

    var shape: ChatMessageShape.Parts {
        switch self {
        case .missing:
            .missing
        case let .string(string):
            .string(length: string.count)
        case let .parts(parts):
            .blocks(parts.map(\.block))
        case .other:
            .other
        }
    }
}

/// The fields read from a message's `__openclaw` and `openclawStreamFallback` objects. Each reads
/// as nil when it's missing or of another type.
private struct LenientMessageMetadata: Decodable {
    let runId: String?
    let id: String?
    let truncated: Bool?
    let source: String?
    let seq: Int?
    let idempotencyKey: String?

    private enum CodingKeys: String, CodingKey {
        case runId
        case id
        case truncated
        case source
        case seq
        case idempotencyKey
    }

    init(from decoder: any Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        runId = try? container?.decodeIfPresent(String.self, forKey: .runId)
        id = try? container?.decodeIfPresent(String.self, forKey: .id)
        truncated = try? container?.decodeIfPresent(Bool.self, forKey: .truncated)
        source = try? container?.decodeIfPresent(String.self, forKey: .source)
        seq = try? container?.decodeIfPresent(Int.self, forKey: .seq)
        idempotencyKey = try? container?.decodeIfPresent(String.self, forKey: .idempotencyKey)
    }
}

/// One part of a message's content: its text, or nil when it isn't a text part, and its shape.
private struct LenientPart: Decodable {
    private static let textTypes: Set<String> = ["text", "output_text", "input_text"]

    let text: String?
    let block: ChatMessageShape.Block

    private enum CodingKeys: String, CodingKey {
        case type
        case text
        case thinking
    }

    init(from decoder: any Decoder) throws {
        if let string = try? decoder.singleValueContainer().decode(String.self) {
            text = string
            block = ChatMessageShape.Block(type: "text", length: string.count)
            return
        }
        guard let container = try? decoder.container(keyedBy: CodingKeys.self) else {
            text = nil
            block = ChatMessageShape.Block(type: "other", length: 0)
            return
        }
        let type = try? container.decodeIfPresent(String.self, forKey: .type)
        let partText = try? container.decodeIfPresent(String.self, forKey: .text)
        if let type, !Self.textTypes.contains(type) {
            text = nil
            let thinking = try? container.decodeIfPresent(String.self, forKey: .thinking)
            block = ChatMessageShape.Block(type: type, length: type == "thinking" ? thinking?.count ?? 0 : 0)
        } else {
            text = partText
            block = ChatMessageShape.Block(type: type ?? "text", length: partText?.count ?? 0)
        }
    }
}
