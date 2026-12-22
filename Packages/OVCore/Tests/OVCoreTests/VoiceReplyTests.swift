// OpenVision OC - VoiceReplyTests.swift
// What is spoken of a voice request's reply (docs/fork/PLAN.md section 7; docs/fork/DECISIONS.md 46,
// 53, 92, 93 and 98): streamed sentences once each, a message-tool message once, a normal reply's own
// message never twice, and the abort notice never.

import OVCore
import Testing

struct VoiceReplyTests {
    private let run = "run-1"

    private func text(_ text: String) -> GatewayClient.Reply {
        .text(runId: run, fullText: text)
    }

    private func ended(_ text: String, _ outcome: ChatStreamReducer.Outcome = .final) -> GatewayClient.Reply {
        .ended(runId: run, outcome: outcome, text: text)
    }

    private func message(_ text: String, id: String = "m1", incomplete: Bool = false) -> GatewayClient.Reply {
        .sessionMessage(ChatSessionMessage(messageId: id, runId: run, text: text, isIncomplete: incomplete))
    }

    /// Everything spoken, and how it ended.
    private func play(_ replies: [GatewayClient.Reply]) -> (VoiceReply, [String], VoiceReply.Ending?) {
        var reply = VoiceReply()
        var spoken: [String] = []
        var ending: VoiceReply.Ending?
        for next in replies {
            let step = reply.apply(next)
            spoken += step.sentences
            ending = step.ending ?? ending
        }
        return (reply, spoken, ending)
    }

    @Test func aStreamedReplyIsSpokenOnceWithItsOwnMessage() {
        let whole = "It's nine. Your first meeting is at ten."
        let (reply, spoken, ending) = play([
            text("It's nine. Your"), text(whole), text(""), message(whole), ended(whole)
        ])
        #expect(spoken == ["It's nine.", "Your first meeting is at ten."])
        #expect(ending == .finished)
        #expect(reply.text == whole)
    }

    @Test func aMessageToolReplyIsSpokenWhenItsRunEndsEmpty() {
        let (reply, spoken, ending) = play([message("The tests passed. All **forty**."), ended("")])
        #expect(spoken == ["The tests passed.", "All forty."])
        #expect(ending == .finished)
        #expect(reply.text == "The tests passed. All **forty**.")
    }

    @Test func aMessageThatComesAfterTheEmptyEndIsStillSpoken() {
        let (_, spoken, ending) = play([ended(""), message("Here it is.")])
        #expect(spoken == ["Here it is."])
        #expect(ending == .finished)
        let waiting = play([ended("")])
        #expect(waiting.1.isEmpty)
        #expect(waiting.2 == nil, "its message may still come")
    }

    @Test func aMessageAndADifferentReplyAreBothSpokenInOrder() {
        let early = play([message("First part."), ended("Sent.")])
        #expect(early.1 == ["First part.", "Sent."])
        #expect(early.0.text == "First part.\n\nSent.")
        let late = play([text("Looking it up. "), message("Found it."), ended("Looking it up. Done.")])
        #expect(late.1 == ["Looking it up.", "Done.", "Found it."])
    }

    @Test func aReplyCutShortIsFinishedFromItsWholeMessage() {
        let whole = "One. Two. Three. Four."
        let (reply, spoken, _) = play([text("One. Two."), message(whole), ended("One. Two.")])
        #expect(spoken == ["One.", "Two.", "Three.", "Four."])
        #expect(reply.text == whole)
    }

    @Test func aCutCopyOfALongReplyIsNotSpokenAgain() {
        let whole = String(repeating: "A long sentence goes on here. ", count: 30)
        let cut = String(whole.prefix(400)) + "\n...(truncated)..."
        let (_, spoken, _) = play([message(cut, incomplete: true), ended(whole)])
        #expect(spoken.count == 30)
    }

    @Test func endingsWithoutAnAnswer() {
        #expect(play([.unanswered(runId: run)]).2 == .failed(message: VoiceReply.unanswered))
        #expect(play([ended(""), .unanswered(runId: run)]).2 == .failed(message: VoiceReply.unanswered))
        #expect(play([ended("", .error(message: "Rate limited."))]).2 == .failed(message: "Rate limited."))
        let notice = play([text("\u{2699}\u{FE0F} Agent was aborted."), ended("\u{2699}\u{FE0F} Agent was aborted.")])
        #expect(notice.1.isEmpty)
        #expect(notice.2 == .finished)
        let stopped = play([text("One. Two"), ended("One. Two", .aborted)])
        #expect(stopped.1 == ["One."])
        #expect(stopped.2 == .finished)
    }

    @Test func anAnswerThatIsOnlyCodeSaysSo() {
        #expect(play([ended("```\nlet x = 1\n```")]).1 == [VoiceReply.nothingToRead])
    }

    @Test func nothingIsTakenAfterTheEnd() {
        let (_, spoken, _) = play([ended("Done."), text("Done. More. "), message("Again.")])
        #expect(spoken == ["Done."])
    }

    @Test func failuresAreOneShortSentence() {
        #expect(VoiceReply.spokenFailure("Rate limited. See https://example.com/x") == "Rate limited.")
        #expect(VoiceReply.spokenFailure(nil) == VoiceReply.spokenFailure(String(repeating: "x", count: 900)))
    }
}
