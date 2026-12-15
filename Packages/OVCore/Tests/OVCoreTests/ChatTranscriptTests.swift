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
        #expect(transcript.apply(.text(runId: run, fullText: "Two")) == nil)
        #expect(transcript.streamingRunId == run)
        transcript.apply(.text(runId: run, fullText: "Two meetings"))
        #expect(shown(transcript) == ["What's on today?", "Two meetings"])
        let finished = transcript.apply(.ended(runId: run, outcome: .final, text: "Two meetings."))
        #expect(finished?.text == "Two meetings.")
        #expect(finished?.status == .complete)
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
        #expect(transcript.apply(.ended(runId: run, outcome: .final, text: "Two meetings.")) != nil)
        #expect(transcript.apply(.ended(runId: run, outcome: .final, text: "Two meetings.")) == nil)
        #expect(transcript.apply(.text(runId: run, fullText: "Two")) == nil)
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
        #expect(stopped?.status == .stopped)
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
}
