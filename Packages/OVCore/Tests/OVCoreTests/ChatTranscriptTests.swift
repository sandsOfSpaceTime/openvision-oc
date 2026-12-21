// OpenVision OC - ChatTranscriptTests.swift
// The typed chat's messages: one per turn and one per run, however often either is repeated
// (docs/fork/PLAN.md sections 6 and 12).

import Foundation
import OVCore
import Testing

struct ChatTranscriptTests {
    private let turn = ChatTurn(sessionKey: GatewayClient.defaultSessionKey, message: "What's on today?")
    private var run: String { turn.params.idempotencyKey }

    private func shown(_ transcript: ChatTranscript) -> [String] {
        transcript.messages.map(\.text)
    }

    @Test("A turn and its reply are two messages, the reply growing in place")
    func streams() {
        var transcript = ChatTranscript()
        transcript.send(turn)
        #expect(transcript.messages.map(\.status) == [.sending])
        #expect(transcript.isWaitingForReply)
        #expect(transcript.activeRunId == run)
        transcript.accepted(turn)
        #expect(transcript.messages.map(\.status) == [.sent])
        #expect(transcript.messages.map(\.id) == [ChatTranscript.messageId(of: turn)])
        #expect(transcript.apply(.text(runId: run, fullText: "Two")).isEmpty)
        #expect(transcript.streamingRunId == run)
        transcript.apply(.text(runId: run, fullText: "Two meetings"))
        #expect(shown(transcript) == ["What's on today?", "Two meetings"])
        let finished = transcript.apply(.ended(runId: run, outcome: .final, text: "Two meetings."))
        #expect(finished.map(\.text) == ["Two meetings."])
        #expect(finished.map(\.status) == [.complete])
        #expect(shown(transcript) == ["What's on today?", "Two meetings."])
        #expect(transcript.streamingRunId == nil)
        #expect(!transcript.isWaitingForReply)
    }

    @Test("A drop and a retry double nothing: one question, one reply, one ending")
    func dropAndRetry() {
        var transcript = ChatTranscript()
        transcript.send(turn)
        transcript.failed(turn, message: "The connection dropped.")
        transcript.send(turn)
        transcript.apply(.text(runId: run, fullText: "Two"))
        // The reply proves that the turn arrived, though its acknowledgement was lost.
        #expect(transcript.messages.first?.status == .sent)
        transcript.failed(turn, message: "The connection dropped.")
        #expect(transcript.messages.first?.status == .sent)
        // After the reconnect, history's run is adopted with the text so far, and then it ends twice.
        transcript.apply(.text(runId: run, fullText: "Two meetings"))
        #expect(transcript.apply(.ended(runId: run, outcome: .final, text: "Two meetings.")).count == 1)
        #expect(transcript.apply(.ended(runId: run, outcome: .final, text: "Two meetings.")).isEmpty)
        #expect(transcript.apply(.text(runId: run, fullText: "Two")).isEmpty)
        #expect(shown(transcript) == ["What's on today?", "Two meetings."])
    }

    @Test("A retraction empties the reply, and the ending fills it")
    func retraction() {
        var transcript = ChatTranscript()
        transcript.apply(.text(runId: "run-1", fullText: "Two"))
        transcript.apply(.text(runId: "run-1", fullText: ""))
        #expect(shown(transcript) == [""])
        transcript.apply(.ended(runId: "run-1", outcome: .final, text: "Two meetings."))
        #expect(shown(transcript) == ["Two meetings."])
    }

    @Test("A stopped reply keeps its text; the gateway's abort notice is never shown")
    func stopped() {
        var transcript = ChatTranscript()
        transcript.apply(.text(runId: "run-1", fullText: "One, two"))
        let stopped = transcript.apply(.ended(runId: "run-1", outcome: .aborted, text: "One, two"))
        #expect(stopped.map(\.status) == [.stopped])
        transcript.apply(.ended(runId: "run-2", outcome: .final, text: StopCommand.abortNotice))
        #expect(transcript.messages.map(\.status) == [.stopped, .stopped])
        #expect(shown(transcript) == ["One, two", ""])
    }

    @Test("A failed run says why, or says that it failed")
    func failedRun() {
        var transcript = ChatTranscript()
        transcript.apply(.text(runId: "run-1", fullText: "One"))
        transcript.apply(.ended(runId: "run-1", outcome: .error(message: "Model overloaded."), text: ""))
        transcript.apply(.ended(runId: "run-2", outcome: .error(message: nil), text: ""))
        #expect(transcript.messages.map(\.status) == [
            .failed("Model overloaded."),
            .failed(ChatTranscript.unexplainedFailure)
        ])
        #expect(shown(transcript) == ["One", ""])
    }

    @Test("A newer run ends the one before it, which its late events can't revive")
    func superseded() {
        var transcript = ChatTranscript()
        transcript.apply(.text(runId: "run-1", fullText: "One"))
        transcript.apply(.text(runId: "run-2", fullText: "Two"))
        #expect(transcript.messages.map(\.status) == [.stopped, .streaming])
        #expect(transcript.streamingRunId == "run-2")
        #expect(transcript.activeRunId == "run-2")
        transcript.apply(.text(runId: "run-1", fullText: "One more"))
        #expect(shown(transcript) == ["One", "Two"])
    }

    @Test("A stop command needs no reply, and a failed send waits for none")
    func noReplyExpected() {
        var transcript = ChatTranscript()
        transcript.send(turn)
        transcript.stopCommandDone(turn)
        #expect(!transcript.isWaitingForReply)
        let next = ChatTurn(sessionKey: GatewayClient.defaultSessionKey, message: "And tomorrow?")
        transcript.send(next)
        transcript.failed(next, message: "That's too big to send.")
        #expect(!transcript.isWaitingForReply)
        #expect(transcript.messages.last?.status == .failed("That's too big to send."))
    }

    @Test("The oldest messages go once the limit is reached")
    func limited() {
        var transcript = ChatTranscript(limit: 3)
        for number in 1...5 {
            transcript.apply(.ended(runId: "run-\(number)", outcome: .final, text: "\(number)"))
        }
        #expect(shown(transcript) == ["3", "4", "5"])
        transcript.removeAll()
        #expect(transcript.messages.isEmpty)
    }

    // MARK: Session messages (docs/fork/DECISIONS.md 92 and 93)

    private func message(_ id: String, _ text: String, run: String? = nil, incomplete: Bool = false) -> GatewayClient.Reply {
        .sessionMessage(ChatSessionMessage(messageId: id, runId: run, text: text, isIncomplete: incomplete))
    }

    private func roles(_ transcript: ChatTranscript) -> [ChatTranscript.Message.Role] {
        transcript.messages.map(\.role)
    }

    @Test("A session message shows once, however often it comes")
    func sessionMessageOnce() {
        var transcript = ChatTranscript()
        #expect(transcript.apply(message("m-1", "A haiku.")).map(\.text) == ["A haiku."])
        #expect(transcript.apply(message("m-1", "A haiku.")).isEmpty)
        #expect(shown(transcript) == ["A haiku."])
    }

    @Test("A message-tool reply waits for its run, and the empty final leaves no empty bubble")
    func messageToolReply() {
        var transcript = ChatTranscript()
        transcript.send(turn)
        transcript.accepted(turn)
        #expect(transcript.apply(message("m-1", "Rain on the roof", run: run)).isEmpty)
        #expect(shown(transcript) == ["What's on today?"])
        let finished = transcript.apply(.ended(runId: run, outcome: .final, text: ""))
        #expect(finished.map(\.text) == ["Rain on the roof"])
        #expect(shown(transcript) == ["What's on today?", "Rain on the roof"])
        #expect(transcript.messages.map(\.status) == [.complete, .complete])
        #expect(!transcript.isWaitingForReply)
        // The second final the gateway sends changes nothing.
        #expect(transcript.apply(.ended(runId: run, outcome: .final, text: "")).isEmpty)
    }

    @Test("A reply's own session message, sent before its final, never shows twice")
    func replyNotDoubled() {
        var transcript = ChatTranscript()
        transcript.send(turn)
        transcript.accepted(turn)
        transcript.apply(.text(runId: run, fullText: "Two"))
        transcript.apply(message("m-1", "Two meetings.", run: run))
        let finished = transcript.apply(.ended(runId: run, outcome: .final, text: "Two meetings."))
        #expect(finished.map(\.text) == ["Two meetings."])
        #expect(shown(transcript) == ["What's on today?", "Two meetings."])
        // Late, after a reconnect's reconcile: still once.
        #expect(transcript.apply(message("m-1", "Two meetings.", run: run)).isEmpty)
        #expect(transcript.apply(message("m-9", "Two meetings.")).isEmpty)
    }

    @Test("Held messages take their place by when they came: before the reply's text, or after it")
    func heldOrder() {
        var transcript = ChatTranscript()
        transcript.send(turn)
        transcript.accepted(turn)
        transcript.apply(message("m-1", "Sent first.", run: run))
        transcript.apply(.text(runId: run, fullText: "Counting the words first."))
        transcript.apply(message("m-2", "Rain on the roof", run: run))
        let finished = transcript.apply(.ended(runId: run, outcome: .final, text: "Counting the words first."))
        let order = ["Sent first.", "Counting the words first.", "Rain on the roof"]
        #expect(finished.map(\.text) == order)
        #expect(shown(transcript) == ["What's on today?"] + order)
        #expect(roles(transcript) == [.user, .agent, .agent, .agent])
    }

    @Test("A message with no run waits for the run going on, and shows at once when none is")
    func messageWithoutRun() {
        var transcript = ChatTranscript()
        transcript.send(turn)
        #expect(transcript.apply(message("m-1", "From the agent.")).isEmpty)
        // It came before any of the reply's text, so it shows before the reply.
        transcript.apply(.ended(runId: run, outcome: .final, text: "Done."))
        #expect(shown(transcript) == ["What's on today?", "From the agent.", "Done."])
        #expect(transcript.apply(message("m-2", "Later.")).map(\.text) == ["Later."])
    }

    @Test("A run that left nothing says so under the question")
    func unanswered() {
        var transcript = ChatTranscript()
        transcript.send(turn)
        transcript.accepted(turn)
        transcript.apply(.ended(runId: run, outcome: .final, text: ""))
        transcript.apply(.unanswered(runId: run))
        #expect(shown(transcript) == ["What's on today?"])
        #expect(transcript.messages.map(\.status) == [.unanswered])
        #expect(!ChatTranscript.unansweredNote.isEmpty)
    }

    @Test("An unanswered note never covers a reply that came")
    func unansweredAfterReply() {
        var transcript = ChatTranscript()
        transcript.send(turn)
        transcript.apply(.ended(runId: run, outcome: .final, text: "Two meetings."))
        transcript.apply(.unanswered(runId: run))
        #expect(transcript.messages.map(\.status) == [.sent, .complete])
    }

    @Test("A message that couldn't be loaded whole is marked incomplete")
    func incomplete() {
        var transcript = ChatTranscript()
        transcript.apply(message("m-1", "The first 8,000 characters", incomplete: true))
        #expect(transcript.messages.map(\.status) == [.incomplete])
    }

    @Test("An empty final after streamed text never removes it")
    func emptyEndKeepsText() {
        var transcript = ChatTranscript()
        transcript.send(turn)
        transcript.apply(.text(runId: run, fullText: "Counting"))
        // The client ends a run with the text that streamed when the final has none.
        transcript.apply(.ended(runId: run, outcome: .final, text: "Counting"))
        #expect(shown(transcript) == ["What's on today?", "Counting"])
    }

    // MARK: A stream that stopped short (docs/fork/DECISIONS.md 98; build 4.1's D30)

    @Test("The run's own message, longer than the reply that streamed, takes its place: one bubble, whole")
    func wholeMessageTakesTheReplysPlace() {
        var transcript = ChatTranscript()
        transcript.send(turn)
        transcript.accepted(turn)
        transcript.apply(.text(runId: run, fullText: "You have two meetings"))
        // The gateway sends the run's own message just before its final; the stream stopped short.
        let whole = "You have two meetings today, at 10 and at 3."
        transcript.apply(message("m-1", whole, run: run))
        let finished = transcript.apply(.ended(runId: run, outcome: .final, text: "You have two meetings"))
        #expect(finished.map(\.text) == [whole])
        #expect(shown(transcript) == ["What's on today?", whole])
        #expect(roles(transcript) == [.user, .agent])
        #expect(transcript.messages.last?.status == .complete)
    }

    @Test("A longer copy of an ended reply fills it in Chat and adds nothing for History")
    func lateWholeMessageFillsTheReply() {
        var transcript = ChatTranscript()
        transcript.send(turn)
        transcript.apply(.text(runId: run, fullText: "You have two"))
        let ended = transcript.apply(.ended(runId: run, outcome: .final, text: "You have two"))
        #expect(ended.map(\.text) == ["You have two"])
        #expect(transcript.apply(message("m-1", "You have two meetings today.", run: run)).isEmpty)
        #expect(shown(transcript) == ["What's on today?", "You have two meetings today."])
        // Again, or from a reconnect's reconcile: nothing more.
        #expect(transcript.apply(message("m-1", "You have two meetings today.", run: run)).isEmpty)
        #expect(shown(transcript).count == 2)
    }

    @Test("Only a whole copy from the reply's own run takes its place")
    func onlyItsOwnWholeCopy() {
        var transcript = ChatTranscript()
        transcript.send(turn)
        transcript.apply(.text(runId: run, fullText: "You have two"))
        // A message of the run that doesn't start with the reply, and a copy that couldn't be
        // loaded whole, show after it.
        transcript.apply(message("m-1", "A note.", run: run))
        transcript.apply(message("m-2", "You have two meetings, and", run: run, incomplete: true))
        let finished = transcript.apply(.ended(runId: run, outcome: .final, text: "You have two"))
        #expect(finished.map(\.text) == ["You have two", "A note.", "You have two meetings, and"])
        // A longer copy from another run shows on its own.
        let other = transcript.apply(message("m-3", "You have two meetings today.", run: "other-run"))
        #expect(other.map(\.text) == ["You have two meetings today."])
        #expect(shown(transcript).filter { $0 == "You have two" }.count == 1)
    }
}
