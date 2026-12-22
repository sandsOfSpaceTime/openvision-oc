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
