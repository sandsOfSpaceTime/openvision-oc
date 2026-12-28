// OpenVision OC - GatewayChat.swift
// The typed chat behind the Chat tab (docs/fork/PLAN.md section 6; decision 85): what you type goes
// to the agent through GatewayService, and its replies grow in place as they stream. Messages the
// agent sends with the message tool show too, once each (decision 92). Replies to voice requests
// stay on the Voice tab. Each question and finished reply or message also goes to History, once.

import Combine
import Foundation
import OVCore

@MainActor
final class GatewayChat: ObservableObject {
    static let shared = GatewayChat(gateway: .shared, history: .init(
        addQuestion: { ConversationManager.shared.addUserMessage($0) },
        addReply: { ConversationManager.shared.addAssistantMessage($0) }
    ))

    /// Where finished messages are kept.
    struct History {
        var addQuestion: @MainActor (String) -> Void
        var addReply: @MainActor (String) -> Void
    }

    @Published private(set) var transcript = ChatTranscript()

    let gateway: GatewayService
    private let history: History
    private var subscription: AnyCancellable?
    /// Turns that failed and can be sent again, by their message's id.
    private var unsent: [String: ChatTurn] = [:]

    init(gateway: GatewayService, history: History) {
        self.gateway = gateway
        self.history = history
        subscription = gateway.replies.sink { [weak self] reply in
            self?.receive(reply)
        }
    }

    // MARK: - Sending

    @discardableResult
    func send(_ text: String) -> Task<Void, Never>? {
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return nil }
        // A message while a reply is still coming steers the agent instead of queueing behind it.
        let turn = ChatTurn(
            sessionKey: gateway.sessionKey,
            message: message,
            queueMode: transcript.activeRunId == nil ? nil : .interrupt,
            // Tells the agent that this was typed, and that Markdown shows (decision 116).
            workContext: .forTyped(message)
        )
        if !StopCommand.isStopCommand(message) {
            history.addQuestion(message)
        }
        return deliver(turn)
    }

    /// Whether a message that failed can be sent again.
    func canRetry(_ message: ChatTranscript.Message) -> Bool {
        unsent[message.id] != nil
    }

    /// Sends a failed message again, as the same turn, so the gateway never runs it twice.
    @discardableResult
    func retry(_ message: ChatTranscript.Message) -> Task<Void, Never>? {
        guard let turn = unsent[message.id] else { return nil }
        return deliver(turn)
    }

    /// Stops the reply.
    @discardableResult
    func stop() -> Task<Void, Never>? {
        guard let runId = transcript.activeRunId else { return nil }
        OCLog.info(.gateway, "Stopping a reply from the chat")
        return Task { await gateway.abort(runId: runId) }
    }

    private func deliver(_ turn: ChatTurn) -> Task<Void, Never>? {
        transcript.send(turn)
        let id = ChatTranscript.messageId(of: turn)
        unsent[id] = nil
        return Task {
            // A stop word isn't a turn: it stops whatever the session is doing (decision 54).
            if StopCommand.isStopCommand(turn.params.message) {
                await gateway.abort(runId: nil)
                transcript.stopCommandDone(turn)
                return
            }
            do {
                switch try await gateway.send(turn, from: .chat) {
                case .accepted:
                    transcript.accepted(turn)
                case .stopped:
                    transcript.stopCommandDone(turn)
                }
            } catch {
                unsent[id] = turn
                transcript.failed(turn, message: error.localizedDescription)
            }
        }
    }

    // MARK: - Receiving

    private func receive(_ reply: GatewayReply) {
        guard reply.origin != .voice else { return }
        for finished in transcript.apply(reply.reply) where finished.role == .agent && !finished.text.isEmpty {
            history.addReply(finished.text)
        }
    }

    func clear() {
        transcript.removeAll()
        unsent = [:]
    }
}
