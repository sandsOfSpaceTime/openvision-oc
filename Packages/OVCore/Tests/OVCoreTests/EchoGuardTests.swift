// OpenVision OC - EchoGuardTests.swift
// The backstop that keeps a reply from interrupting itself (docs/fork/PLAN.md section 7).

import OVCore
import Testing

struct EchoGuardTests {
    @Test func onlyWordsOfTheSentenceBeingSpokenAreEcho() {
        var guardian = EchoGuard(phrase: "Hey Jarvis")
        #expect(!guardian.isEcho("the meeting", at: .zero), "nothing is spoken")
        guardian.started("The meeting is at nine.", at: .zero)
        #expect(guardian.isEcho("Meeting is at", at: .seconds(1)))
        #expect(!guardian.isEcho("meeting is cancelled", at: .seconds(1)))
        #expect(!guardian.isEcho("", at: .seconds(1)), "nothing heard isn't echo")
    }

    @Test func theLastSentenceStillCountsForAMoment() {
        var guardian = EchoGuard(phrase: "Hey Jarvis")
        guardian.started("Bring an umbrella.", at: .zero)
        guardian.started("It rains at five.", at: .seconds(2))
        #expect(guardian.isEcho("umbrella it rains", at: .seconds(3)))
        #expect(!guardian.isEcho("umbrella", at: .seconds(4)))
        guardian.ended(at: .seconds(5))
        #expect(guardian.isEcho("at five", at: .seconds(6)))
        #expect(!guardian.isEcho("at five", at: .seconds(7)))
    }

    /// The reply says it at 0.5 s a word, and the recognizer is `lag` behind.
    private func replying(_ sentence: String) -> EchoGuard {
        var guardian = EchoGuard(phrase: "Hey Jarvis")
        guardian.started(sentence, at: .zero)
        var marks: [SpeechTimeline.Mark] = []
        var place = 0
        for word in sentence.split(separator: " ") {
            marks.append(.init(location: place, length: word.count, start: .milliseconds(500 * marks.count)))
            place += word.count + 1
        }
        guardian.played(SpeechTimeline(sentence: sentence, marks: marks), position: .zero, at: .zero)
        return guardian
    }

    @Test func onlyWordsBeingPlayedWhenTheyWereHeardAreDropped() {
        // "for" is played at 2 s, "a" at 2.5, "short" at 3, "trip" at 3.5.
        let guardian = replying("Here is an itinerary for a short trip to Goa")
        let echo: [Duration] = [.milliseconds(2_500), .milliseconds(3_000), .milliseconds(3_500)]
        #expect(guardian.leadingEcho(in: "for a short", heardAt: echo) == 3)
        // The same words, said by you two seconds later.
        #expect(guardian.leadingEcho(in: "for a short", heardAt: echo.map { $0 + .seconds(2) }) == 0)
        // An echo, and then you: nothing after your first word is dropped, though the reply says it too.
        let words = "for a give me a short trip to Kerala"
        #expect(guardian.leadingEcho(in: words, heardAt: [.milliseconds(3_000)]) == 2)
        // Not in the reply's order.
        #expect(guardian.leadingEcho(in: "short a", heardAt: [.milliseconds(3_200)]) == 1)
        #expect(guardian.leadingEcho(in: "", heardAt: []) == 0)
    }

    @Test func thePlayersPositionMovesTheWords() {
        var guardian = replying("One two three four")
        // The player stood still for 5 s after the first second.
        guardian.played(SpeechTimeline(sentence: "One two three four", marks: [
            .init(location: 0, length: 3, start: .zero), .init(location: 4, length: 3, start: .milliseconds(500)),
            .init(location: 8, length: 5, start: .seconds(1)), .init(location: 14, length: 4, start: .milliseconds(1_500))
        ]), position: .seconds(1), at: .seconds(6))
        #expect(guardian.leadingEcho(in: "three four", heardAt: [.milliseconds(6_300), .milliseconds(6_900)]) == 2)
        #expect(guardian.leadingEcho(in: "three", heardAt: [.milliseconds(1_300)]) == 0)
    }

    @Test func wordsThatWereCutOffWereNeverPlayed() {
        var guardian = replying("Here is an itinerary for a short trip")
        guardian.ended(at: .seconds(1))
        #expect(guardian.leadingEcho(in: "itinerary", heardAt: [.milliseconds(1_600)]) == 0)
        #expect(guardian.leadingEcho(in: "is", heardAt: [.milliseconds(1_600)]) == 1)
    }

    @Test func withoutMarksTheTimesAreEstimated() {
        var guardian = EchoGuard(phrase: "Hey Jarvis")
        guardian.started("Here is an itinerary for a short trip to Goa", at: .zero)
        #expect(guardian.leadingEcho(in: "an itinerary", heardAt: [.milliseconds(1_200)]) == 2)
        #expect(guardian.leadingEcho(in: "an itinerary", heardAt: [.seconds(6)]) == 0)
    }

    @Test func echoStaysEchoWhenTheReplyHasMovedOn() {
        var guardian = EchoGuard(phrase: "Hey Jarvis")
        guardian.started("Bring an umbrella.", at: .zero)
        guardian.started("It rains.", at: .seconds(2))
        guardian.started("Until five.", at: .seconds(9))
        #expect(guardian.isEcho("umbrella it rains", heardAt: [.seconds(1), .seconds(3), .seconds(3)]))
        #expect(!guardian.isEcho("until", heardAt: [.seconds(3)]), "not yet spoken")
    }

    @Test func theWakePhraseInASentenceDoesNotCountWhileItIsSpoken() {
        var guardian = EchoGuard(phrase: "Hey Jarvis")
        guardian.started("Say \"Hey, Jarvis\" to wake me.", at: .zero)
        #expect(guardian.isSpeakingWakePhrase(at: .seconds(1)))
        guardian.started("Then ask.", at: .seconds(2))
        #expect(guardian.isSpeakingWakePhrase(at: .seconds(3)))
        #expect(!guardian.isSpeakingWakePhrase(at: .seconds(4)))
    }

    @Test func anIgnoredWakeIsNotCountedAndTheNextOneWakes() {
        var matcher = WakePhraseMatcher(phrase: "Hey Jarvis")
        let ignored = matcher.update("say hey jarvis", isFinal: false, at: .zero, ignoresWake: true)
        #expect(ignored == nil)
        #expect(matcher.hits == 0)
        let again = matcher.update("say hey jarvis to", isFinal: false, at: .seconds(1))
        #expect(again == nil, "already heard")
        let update = matcher.update("say hey jarvis to hey jarvis stop", isFinal: false, at: .seconds(1))
        #expect(update == .wake(request: "stop"))
        #expect(matcher.hits == 1)
        #expect(matcher.withoutLeadingPhrase("Hey Jarvis, stop") == "stop")
        #expect(matcher.withoutLeadingPhrase("Ask hey Jarvis") == "Ask hey Jarvis")
        #expect(matcher.isIn("so hey, Jarvis"))
    }
}
