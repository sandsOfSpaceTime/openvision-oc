// OpenVision OC - ChatReplyRecovery.swift
// Finds the reply of a run that ended while the socket was down, in a `chat.history` page
// (docs/fork/PLAN.md section 6; docs/fork/DECISIONS.md 47 and 91). Ported from OpenClaw
// 2026.11.3's packages/gateway-client/src/run-recovery-text.ts (MIT; see THIRD_PARTY_NOTICES.md).
// This is the fast path for the page read after each connect; when it can't give the whole reply,
// GatewayClient pages back through the history and fetches cut messages whole, as that file does.

extension ChatHistoryPage {
    /// What a page holds of one run's reply.
    public enum RunReply: Sendable, Equatable {
        /// The reply: the run's assistant messages, joined as the live stream joins them.
        case text(String)
        /// The page has no assistant message from the run.
        case notFound
        /// A message of the reply was cut short, so the whole reply isn't here.
        case truncated
    }

    /// The reply run `runId` left in this page: its assistant messages in order, each counted once,
    /// stream segments left out.
    public func reply(forRun runId: String) -> RunReply {
        let parts = Self.replyMessages(of: runId, in: messages)
        guard !parts.isEmpty else { return .notFound }
        guard !parts.contains(where: \.isTruncated) else { return .truncated }
        return .text(Self.joinReply(parts))
    }

    /// Run `runId`'s reply messages in `messages`, in order, each id once.
    static func replyMessages(of runId: String, in messages: [ChatMessage]) -> [ChatMessage] {
        var seen = Set<String>()
        return messages.filter { message in
            guard message.isReply(of: runId) else { return false }
            if let id = message.messageId {
                return seen.insert(id).inserted
            }
            return true
        }
    }

    /// Joins a reply's messages as the live stream joins a run's items: two newlines between them,
    /// counting any the texts already have.
    static func joinReply(_ parts: [ChatMessage]) -> String {
        var reply = ""
        for part in parts {
            if !reply.isEmpty, !part.text.isEmpty {
                let trailing = reply.hasSuffix("\n\n") ? 2 : reply.hasSuffix("\n") ? 1 : 0
                let leading = part.text.hasPrefix("\n\n") ? 2 : part.text.hasPrefix("\n") ? 1 : 0
                reply += String(repeating: "\n", count: max(0, 2 - trailing - leading))
            }
            reply += part.text
        }
        return reply
    }
}
