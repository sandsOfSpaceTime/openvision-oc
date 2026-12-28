// OpenVision OC - UtteranceTranscriptTests.swift
// Joining the recognizer's phrases into utterances (docs/fork/PLAN.md section 7): revisions replace
// the open phrase, and what belongs to an utterance that ended never shows in the next one.

import OVCore
import Testing

struct UtteranceTranscriptTests {
    private func piece(_ text: String, _ start: Int, _ end: Int, final: Bool = false) -> UtteranceTranscript.Piece {
        .init(text: text, start: .milliseconds(start), end: .milliseconds(end), isFinal: final)
    }

    @Test func revisionsReplaceTheOpenPhraseAndFinalsStay() {
        var transcript = UtteranceTranscript()
        var changed = false
        changed = transcript.add(piece("Hey", 0, 300))
        #expect(changed)
        changed = transcript.add(piece("Hey Jarvis", 0, 700))
        #expect(changed)
        #expect(!transcript.isSettled)
        changed = transcript.add(piece("Hey Jarvis", 0, 700))
        #expect(!changed, "nothing changed")
        transcript.add(piece("Hey Jarvis, ", 0, 700, final: true))
        #expect(transcript.isSettled)
        transcript.add(piece(" what time", 700, 1_200))
        #expect(transcript.text == "Hey Jarvis, what time")
        #expect(transcript.text(afterWords: 2) == "what time")
        #expect(transcript.text(afterWords: 9).isEmpty)
        #expect(transcript.wordCount == 4)
    }

    @Test func aLateFinalOfTheLastUtteranceIsDropped() {
        var transcript = UtteranceTranscript()
        var changed = false
        transcript.add(piece("Hey Jarvis what time is it", 0, 2_000))
        transcript.startNew(at: .milliseconds(2_700))
        #expect(transcript.text.isEmpty)
        changed = transcript.add(piece("Hey Jarvis, what time is it now?", 0, 2_100, final: true))
        #expect(!changed)
        #expect(transcript.text.isEmpty)
        transcript.add(piece("And tomorrow", 3_000, 3_600))
        #expect(transcript.text == "And tomorrow")
    }

    @Test func aPhraseThatGoesOnPastTheCutKeepsOnlyItsNewWords() {
        var transcript = UtteranceTranscript()
        var changed = false
        transcript.add(piece("what time is it", 0, 1_000))
        transcript.startNew(at: .milliseconds(1_700))
        // Revised by a word before it goes on.
        changed = transcript.add(piece("what time is it now", 0, 1_200))
        #expect(!changed)
        transcript.add(piece("what time is it now and tomorrow", 0, 2_500))
        #expect(transcript.text == "and tomorrow")
        transcript.add(piece("what time is it now, and tomorrow?", 0, 2_500, final: true))
        #expect(transcript.text == "and tomorrow?")
        transcript.add(piece("Thanks", 2_500, 2_900))
        #expect(transcript.text == "and tomorrow? Thanks")
    }

    @Test func wordsThatArriveLateButWereSaidAfterASettledUtteranceAreKept() {
        var transcript = UtteranceTranscript()
        transcript.add(piece("Yes.", 0, 500, final: true))
        transcript.startNew(at: .milliseconds(1_000))
        transcript.add(piece("Thank you", 900, 1_600))
        #expect(transcript.text == "Thank you")
    }

    @Test func aResultWithOnlyPunctuationNeverReplacesWords() {
        // Build 8.5: "Stop", and then a final result that was only its full stop.
        var transcript = UtteranceTranscript()
        transcript.add(piece("Stop", 0, 400))
        transcript.add(piece(".", 0, 500, final: true))
        #expect(transcript.text == "Stop")
        #expect(transcript.isSettled)
    }

    @Test func aLatePunctuationOnlyResultDoesNotBringOldWordsBack() {
        var transcript = UtteranceTranscript()
        transcript.add(piece("Hey Jarvis stop", 0, 1_000))
        transcript.startNew(at: .milliseconds(1_500))
        transcript.add(piece(".", 0, 1_100))
        transcript.add(piece("Hey Jarvis stop and go", 0, 2_500))
        #expect(transcript.text == "and go")
    }
}
