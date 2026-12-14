// OpenVision OC - ChatTranscript.swift
// The typed chat's messages (docs/fork/PLAN.md section 6), built from the turns the app sends and
// the replies GatewayClient reports. Pure, so every rule is a unit test on Linux. A run's reply is
// one message however often the gateway or a reconnect repeats it.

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
        }

        public let id: String
        public let role: Role
        public internal(set) var text: String
        public internal(set) var status: Status
    }

    /// The text for a run that failed without saying why.
    public static let unexplainedFailure = "Your agent ran into a problem."

    public private(set) var messages: [Message] = []
    private let limit: Int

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
        append(Message(id: id, role: .user, text: turn.params.message, status: .sending))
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

    /// Applies a reply. Returns the message when this ends it, for the history; nil otherwise,
    /// and nil for a run that already ended.
    @discardableResult
    public mutating func apply(_ reply: GatewayClient.Reply) -> Message? {
        switch reply {
        case let .text(runId, fullText):
            markSent(runId)
            guard let index = openReply(runId) else { return nil }
            messages[index].text = fullText
            return nil
        case let .ended(runId, outcome, text):
            markSent(runId)
            guard let index = openReply(runId) else { return nil }
            if StopCommand.isAbortNotice(text) {
                // The gateway's notice isn't the agent's answer.
                messages[index].status = .stopped
                return messages[index]
            }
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
            return messages[index]
        }
    }

    public mutating func removeAll() {
        messages = []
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
        case .sent, .streaming, .complete, .stopped:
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
