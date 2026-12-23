// OpenVision OC - ChatTranscript.swift
// The typed chat's messages (docs/fork/PLAN.md section 6), built from the turns the app sends and
// the replies GatewayClient reports. Pure, so every rule is a unit test on Linux. A run's reply is
// one message however often the gateway or a reconnect repeats it. The session's own messages
// (docs/fork/DECISIONS.md 92 and 93) show once each, by id. One that arrives while its run is
// going on waits for the run to end, since the gateway sends every reply's own message too, just
// before its final: one whose text the run's reply showed never shows, one that starts with the
// reply's text and goes on is the whole reply and takes its place (decision 98), and the others take
// their place by when they came, before the reply's text if none had streamed yet, else after it.
// An end with no text leaves no empty bubble, and a run that left nothing says so under the question.

import Foundation

/// What the chat screen shows, oldest first.
public struct ChatTranscript: Sendable, Equatable {
    public struct Message: Sendable, Equatable, Identifiable {
        public enum Role: Sendable, Equatable {
            case user
            case agent
        }

        public enum Status: Sendable, Equatable {
            /// Yours, not yet taken by the gateway.
            case sending
            /// Yours, taken by the gateway.
            case sent
            /// The agent's, still growing.
            case streaming
            case complete
            /// The agent's, cut short by a stop or a newer request.
            case stopped
            /// What went wrong, in a short sentence.
            case failed(String)
            /// The agent's, cut short by the gateway, and the whole of it couldn't be loaded.
            case incomplete
            /// Yours: the agent's run ended without a reply.
            case unanswered
        }

        public let id: String
        public let role: Role
        public internal(set) var text: String
        public internal(set) var status: Status
    }

    /// The text for a run that failed without saying why.
    public static let unexplainedFailure = "Your agent ran into a problem."
    /// The note under a question whose run ended without a reply.
    public static let unansweredNote = "Your agent ended without a reply."
    /// The note under a message that couldn't be loaded whole.
    public static let incompleteNote = "Only part of this message could be loaded."

    public private(set) var messages: [Message] = []
    private let limit: Int
    /// A session message waiting for its run to end, and whether the run's reply had text yet.
    private struct Held: Sendable, Equatable {
        let message: ChatSessionMessage
        let afterText: Bool
    }

    /// Session messages waiting for their run to end, by run id, in the order they came.
    private var held: [String: [Held]] = [:]

    /// - Parameter limit: how many messages to keep; the oldest go first.
    public init(limit: Int = 200) {
        self.limit = max(limit, 2)
    }

    /// The run whose reply is still growing, if any.
    public var streamingRunId: String? {
        messages.last { $0.role == .agent && $0.status == .streaming }.map { Self.runId($0) }
    }

    /// The run a stop would end: the reply still growing, or your last message while it waits for
    /// one. The gateway uses a turn's idempotency key as its run id. Nil when nothing is going on.
    public var activeRunId: String? {
        if let streamingRunId {
            return streamingRunId
        }
        guard let last = messages.last, last.role == .user else { return nil }
        return last.status == .sending || last.status == .sent ? Self.runId(last) : nil
    }

    /// True from a send until its reply ends.
    public var isWaitingForReply: Bool {
        activeRunId != nil
    }

    // MARK: Your turns

    /// Adds your message, or marks it as sending again when the turn is being retried.
    public mutating func send(_ turn: ChatTurn) {
        let id = Self.userId(turn.params.idempotencyKey)
        if let index = messages.firstIndex(where: { $0.id == id }) {
            messages[index].status = .sending
            return
        }
        append(Message(id: id, role: .user, text: SpokenRequest.untagged(turn.params.message), status: .sending))
    }

    /// The id of the turn's message.
    public static func messageId(of turn: ChatTurn) -> String {
        userId(turn.params.idempotencyKey)
    }

    /// The gateway took the turn.
    public mutating func accepted(_ turn: ChatTurn) {
        markSent(turn.params.idempotencyKey)
    }

    /// The turn couldn't be sent.
    public mutating func failed(_ turn: ChatTurn, message: String) {
        let id = Self.userId(turn.params.idempotencyKey)
        guard let index = messages.firstIndex(where: { $0.id == id }), messages[index].status == .sending else {
            return
        }
        messages[index].status = .failed(message)
    }

    /// The message was a stop command, not a turn: it needs no reply.
    public mutating func stopCommandDone(_ turn: ChatTurn) {
        let id = Self.userId(turn.params.idempotencyKey)
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[index].status = .complete
    }

    // MARK: The agent's replies

    /// Applies a reply. Returns the messages this finishes, in order, for the history: none while
    /// a reply grows, none for a run that already ended.
    @discardableResult
    public mutating func apply(_ reply: GatewayClient.Reply) -> [Message] {
        switch reply {
        case let .text(runId, fullText):
            markSent(runId)
            guard let index = openReply(runId) else { return [] }
            messages[index].text = fullText
            return []
        case let .ended(runId, outcome, text, _):
            return end(runId, outcome: outcome, text: text)
        case let .sessionMessage(message):
            return show(message)
        case let .unanswered(runId):
            unanswered(runId)
            return []
        }
    }

    public mutating func removeAll() {
        messages = []
        held = [:]
    }

    // MARK: Endings and session messages

    private mutating func end(_ runId: String, outcome: ChatStreamReducer.Outcome, text: String) -> [Message] {
        markSent(runId)
        let id = Self.agentId(runId)
        let existing = messages.firstIndex { $0.id == id }
        if let existing, messages[existing].status != .streaming {
            return []
        }
        if text.isEmpty, outcome == .final {
            // Nothing to show: no empty bubble, and nothing waits any more. The run's messages, if
            // it sent any, show on their own.
            if let existing {
                messages.remove(at: existing)
            }
            if let index = messages.firstIndex(where: { $0.id == Self.userId(runId) }),
               messages[index].status == .sending || messages[index].status == .sent {
                messages[index].status = .complete
            }
            return release(runId, reply: "")
        }
        guard let index = openReply(runId) else { return [] }
        if StopCommand.isAbortNotice(text) {
            // The gateway's notice isn't the agent's answer.
            messages[index].status = .stopped
        } else {
            switch outcome {
            case .final:
                messages[index].text = text
                messages[index].status = .complete
            case .aborted:
                messages[index].text = text
                messages[index].status = .stopped
            case let .error(message):
                if !text.isEmpty {
                    messages[index].text = text
                }
                let reason = message.flatMap { $0.isEmpty ? nil : $0 }
                messages[index].status = .failed(reason ?? Self.unexplainedFailure)
            }
        }
        if outcome == .final || outcome == .aborted, !StopCommand.isAbortNotice(text) {
            takeWhole(runId, at: index)
        }
        let ended = messages[index]
        // For the history, in the order they show.
        let finished = release(runId, reply: ended.text) + [ended]
        let order = Dictionary(messages.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        return finished.sorted { (order[$0.id] ?? 0) < (order[$1.id] ?? 0) }
    }

    /// Shows a session message, holds it while its run is going on, or drops it when it repeats
    /// what its run's reply showed.
    private mutating func show(_ message: ChatSessionMessage) -> [Message] {
        let id = sessionMessageId(message)
        guard !messages.contains(where: { $0.id == id }),
              !held.values.contains(where: { $0.contains { sessionMessageId($0.message) == id } })
        else { return [] }
        if let runId = message.runId {
            markSent(runId)
        }
        // Its run, or the run going on now when the gateway doesn't say.
        if let runId = message.runId ?? activeRunId, runId == activeRunId {
            let reply = messages.first { $0.id == Self.agentId(runId) }
            held[runId, default: []].append(Held(message: message, afterText: !(reply?.text.isEmpty ?? true)))
            return []
        }
        // Its own run's reply, or, when the gateway doesn't name the run, the latest reply.
        let reply = if let runId = message.runId {
            messages.first { $0.id == Self.agentId(runId) }
        } else {
            messages.last { $0.id.hasPrefix(Self.agentId("")) }
        }
        if let reply, Self.repeats(message.text, reply.text) {
            return []
        }
        // A longer copy of its run's ended reply, whose stream stopped short: Chat shows it whole in
        // the reply's place. History keeps what the reply ended with (docs/fork/DECISIONS.md 98).
        if let runId = message.runId, let index = messages.firstIndex(where: { $0.id == Self.agentId(runId) }),
           messages[index].status == .complete || messages[index].status == .stopped,
           Self.isWhole(message, of: messages[index].text) {
            messages[index].text = message.text
            return []
        }
        let shown = sessionMessage(message, id: id)
        append(shown)
        return [shown]
    }

    /// The run ended: shows its held messages around its reply, leaving out what the reply showed.
    private mutating func release(_ runId: String, reply: String) -> [Message] {
        var shown: [Message] = []
        var before = messages.firstIndex { $0.id == Self.agentId(runId) }
        var after = before.map { $0 + 1 }
        for held in held.removeValue(forKey: runId) ?? [] where !Self.repeats(held.message.text, reply) {
            let item = sessionMessage(held.message, id: sessionMessageId(held.message))
            if !held.afterText, let index = before {
                messages.insert(item, at: index)
                before = index + 1
                after = after.map { $0 + 1 }
            } else if let index = after {
                messages.insert(item, at: index)
                after = index + 1
            } else {
                messages.append(item)
            }
            shown.append(item)
        }
        if messages.count > limit {
            messages.removeFirst(messages.count - limit)
        }
        return shown
    }

    /// A held message of the run that starts with its reply's text and goes on is the whole reply,
    /// whose stream stopped short: the longest takes the reply's place instead of showing twice.
    private mutating func takeWhole(_ runId: String, at index: Int) {
        guard var waiting = held[runId] else { return }
        let reply = messages[index].text
        let longest = waiting.indices
            .filter { Self.isWhole(waiting[$0].message, of: reply) }
            .max { waiting[$0].message.text.count < waiting[$1].message.text.count }
        guard let longest else { return }
        messages[index].text = waiting.remove(at: longest).message.text
        held[runId] = waiting
    }

    /// True when `message` is a longer, whole copy of `reply`.
    private static func isWhole(_ message: ChatSessionMessage, of reply: String) -> Bool {
        !message.isIncomplete && message.text.count > reply.count && message.text.continues(reply)
    }

    private mutating func unanswered(_ runId: String) {
        guard !messages.contains(where: { $0.id == Self.agentId(runId) }),
              let index = messages.firstIndex(where: { $0.id == Self.userId(runId) })
        else { return }
        messages[index].status = .unanswered
    }

    private func sessionMessage(_ message: ChatSessionMessage, id: String) -> Message {
        Message(id: id, role: .agent, text: message.text, status: message.isIncomplete ? .incomplete : .complete)
    }

    private func sessionMessageId(_ message: ChatSessionMessage) -> String {
        if let messageId = message.messageId {
            return "session:" + messageId
        }
        let place = message.seq.map(String.init) ?? "text-\(message.text.hashValue)"
        return "session:\(message.runId ?? "none"):\(place)"
    }

    /// True when `text` adds nothing to `reply`.
    private static func repeats(_ text: String, _ reply: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && reply.contains(trimmed)
    }

    // MARK: Internals

    private static func userId(_ key: String) -> String {
        "user:" + key
    }

    private static func agentId(_ runId: String) -> String {
        "agent:" + runId
    }

    /// Both kinds of id end in the run's own.
    private static func runId(_ message: Message) -> String {
        message.id.firstIndex(of: ":").map { String(message.id[message.id.index(after: $0)...]) } ?? message.id
    }

    /// The index of `runId`'s growing reply, added when it's new; nil when that reply ended. A
    /// newer run ends the one before it, as ChatStreamReducer drops it without an ending.
    private mutating func openReply(_ runId: String) -> Int? {
        let id = Self.agentId(runId)
        if let index = messages.firstIndex(where: { $0.id == id }) {
            return messages[index].status == .streaming ? index : nil
        }
        for index in messages.indices where messages[index].role == .agent && messages[index].status == .streaming {
            messages[index].status = .stopped
        }
        append(Message(id: id, role: .agent, text: "", status: .streaming))
        return messages.count - 1
    }

    /// The gateway uses the turn's idempotency key as its run id, so a reply also proves that the
    /// turn arrived, even when its acknowledgement was lost.
    private mutating func markSent(_ key: String) {
        let id = Self.userId(key)
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        switch messages[index].status {
        case .sending, .failed:
            messages[index].status = .sent
        case .sent, .streaming, .complete, .stopped, .incomplete, .unanswered:
            break
        }
    }

    private mutating func append(_ message: Message) {
        messages.append(message)
        if messages.count > limit {
            messages.removeFirst(messages.count - limit)
        }
    }
}
