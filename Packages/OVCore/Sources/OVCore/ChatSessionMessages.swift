// OpenVision OC - ChatSessionMessages.swift
// The session's own messages (docs/fork/DECISIONS.md 92): `session.message` and `sessions.changed`
// from `sessions.messages.subscribe`, and what GatewayClient reports of them. A reply the agent
// sends with the message tool arrives only this way: its run's final carries no message and its
// chat events no text. Shapes follow OpenClaw 2026.11.3's src/gateway/server-session-events.ts
// and the contract test's recordings.

/// A `session.message` payload: a message added to the subscribed session. It goes through the
/// same display projection as `chat.history`, so a long one is cut at 8,000 characters and marked
/// truncated. The session snapshot that rides along isn't read.
public struct SessionMessageEvent: Decodable, Sendable, Equatable {
    public let sessionKey: String
    public let sessionId: String?
    public let message: ChatMessage?
    public let messageId: String?
    public let messageSeq: Int?
    public let runId: String?

    private enum CodingKeys: String, CodingKey {
        case sessionKey
        case sessionId
        case message
        case messageId
        case messageSeq
        case runId
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionKey = try container.decode(String.self, forKey: .sessionKey)
        sessionId = try? container.decodeIfPresent(String.self, forKey: .sessionId)
        message = (try? container.decodeIfPresent(LenientChatMessage.self, forKey: .message))?.message
        messageId = try? container.decodeIfPresent(String.self, forKey: .messageId)
        messageSeq = try? container.decodeIfPresent(Int.self, forKey: .messageSeq)
        runId = try? container.decodeIfPresent(String.self, forKey: .runId)
    }
}

/// A `sessions.changed` payload: the fields read.
public struct SessionsChangedEvent: Decodable, Sendable, Equatable {
    public let sessionKey: String
    public let phase: String?
    public let messageId: String?

    /// True when the session's history must be read again: `phase: "message"` with no message id,
    /// as the gateway sends after a reset or a rewrite of the transcript.
    public var isHistoryReset: Bool {
        phase == "message" && messageId == nil
    }
}

/// An assistant message of the session that Chat may not have shown: from `session.message`, from
/// `chat.history` after a reconnect or a history reset, or from the look after a run that ended
/// with no text. GatewayClient reports each once, by message id.
public struct ChatSessionMessage: Sendable, Equatable {
    public let messageId: String?
    /// The run that wrote it, when the gateway says.
    public let runId: String?
    public let seq: Int?
    public let text: String
    /// True when it was cut short and couldn't be fetched whole: `text` is the cut copy.
    public let isIncomplete: Bool
    /// True when `chat.message.get` fetched it whole.
    public let wasFetchedWhole: Bool
    /// True when `chat.history` had it, after a reconnect or a history reset: it can be old.
    public let wasMissed: Bool
    public let shape: ChatMessageShape?

    public init(
        messageId: String?,
        runId: String?,
        seq: Int? = nil,
        text: String,
        isIncomplete: Bool = false,
        wasFetchedWhole: Bool = false,
        wasMissed: Bool = false,
        shape: ChatMessageShape? = nil
    ) {
        self.messageId = messageId
        self.runId = runId
        self.seq = seq
        self.text = text
        self.isIncomplete = isIncomplete
        self.wasFetchedWhole = wasFetchedWhole
        self.wasMissed = wasMissed
        self.shape = shape
    }
}

/// How an ended reply's text was found, for the log: shapes and counts, no text.
public struct ChatReplyShape: Sendable, Equatable, CustomStringConvertible {
    public enum Source: Sendable, Equatable {
        /// The final, aborted or error event, with its message's shape; nil when it carried none.
        case event(ChatMessageShape?)
        /// `chat.history`, after the run ended unseen: the reply's messages, and how many of them
        /// `chat.message.get` fetched whole.
        case history([ChatMessageShape], fetchedWhole: Int)
        /// The reply couldn't be had, for one of run-recovery-text.ts's reasons, such as
        /// `history-limit-reached`: a fixed string, never the gateway's text.
        case unavailable(reason: String)
    }

    /// What an event whose message showed no text ended with (docs/fork/DECISIONS.md 93 and 98).
    public enum Fallback: Sendable, Equatable {
        /// The text that had streamed.
        case streamedText
        /// The message's content, which carries on from the `streamedLength` characters that had
        /// streamed.
        case content(streamedLength: Int)
    }

    public let source: Source
    /// Nil when the reply's text came from where `source` says.
    public let fallback: Fallback?

    public init(source: Source, fallback: Fallback? = nil) {
        self.source = source
        self.fallback = fallback
    }

    public var description: String {
        let found = switch source {
        case let .event(shape):
            shape.map { "message \($0)" } ?? "no message"
        case let .history(shapes, fetchedWhole):
            "from history, \(shapes.count) messages ["
                + shapes.map(\.description).joined(separator: "; ") + "], fetched whole \(fetchedWhole)"
        case let .unavailable(reason):
            "unavailable: \(reason)"
        }
        return switch fallback {
        case nil:
            found
        case .streamedText:
            found + "; kept the streamed text"
        case let .content(streamedLength):
            found + "; took the content, \(streamedLength) characters had streamed"
        }
    }
}
