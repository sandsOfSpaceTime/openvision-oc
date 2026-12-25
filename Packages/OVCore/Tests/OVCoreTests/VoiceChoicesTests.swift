// OpenVision OC - VoiceChoicesTests.swift
// Which recognizer listens and which voice speaks (docs/fork/PLAN.md section 7), and each request's
// timings for Diagnostics (D7).

import OVCore
import Testing

struct VoiceChoicesTests {
    private func names(_ preference: RecognizerPlan.Preference, _ supported: [RecognizerPlan.Engine: [String]]) -> [String] {
        RecognizerPlan.candidates(preference, supported: supported).map(\.name)
    }

    @Test func indianEnglishComesFirstThenAmerican() {
        let supported: [RecognizerPlan.Engine: [String]] = [
            .speechTranscriber: ["en_US", "de_DE", "en_IN"], .speechRecognizer: ["en-US"]
        ]
        #expect(names(.automatic, supported) == [
            "SpeechTranscriber en-IN", "SpeechTranscriber en-US", "SFSpeechRecognizer en-US"
        ])
    }

    @Test func dictationGoesFirstWhenPickedAndIsNextWhenNot() {
        let supported: [RecognizerPlan.Engine: [String]] = [
            .speechTranscriber: ["en_US"], .dictationTranscriber: ["en_IN"]
        ]
        #expect(names(.dictation, supported) == ["DictationTranscriber en-IN", "SpeechTranscriber en-US"])
        #expect(names(.automatic, supported) == ["SpeechTranscriber en-US", "DictationTranscriber en-IN"])
    }

    @Test func aPhoneThatRecognisesNothingOnTheDeviceHasNoCandidate() {
        #expect(names(.automatic, [:]).isEmpty)
        #expect(names(.older, [.speechTranscriber: ["en_IN"], .speechRecognizer: ["en-IN"]]) == ["SFSpeechRecognizer en-IN"])
        #expect(names(.automatic, [.speechTranscriber: ["de_DE"], .speechRecognizer: []]).isEmpty)
    }

    @Test func theVocabularyStartsWithTheWakePhraseAndHasNoRepeats() {
        #expect(Vocabulary.phrases(wakePhrase: " Hey Jarvis ", list: "MoonShot, LION\nFRS5,, lion , ") == [
            "Hey Jarvis", "MoonShot", "LION", "FRS5"
        ])
        let long = (0..<300).map { "w\($0)" }.joined(separator: ",")
        #expect(Vocabulary.phrases(wakePhrase: "Hey", list: long).count == Vocabulary.limit)
    }

    private let voices: [SpeechVoiceChoice.Voice] = [
        .init(id: "us-premium", language: "en-US", quality: 3),
        .init(id: "in-default", language: "en-IN", quality: 1),
        .init(id: "in-enhanced", language: "en-IN", quality: 2),
        .init(id: "novelty", language: "en-IN", quality: 3, isNovelty: true),
        .init(id: "hindi", language: "hi-IN", quality: 3)
    ]

    @Test func theBestIndianEnglishVoiceSpeaksUnlessYouPickedOne() {
        #expect(SpeechVoiceChoice.best(of: voices, picked: nil)?.id == "in-enhanced")
        #expect(SpeechVoiceChoice.best(of: voices, picked: "us-premium")?.id == "us-premium")
        #expect(SpeechVoiceChoice.best(of: voices, picked: "deleted")?.id == "in-enhanced")
        #expect(SpeechVoiceChoice.best(of: voices.filter { $0.language != "en-IN" }, picked: nil)?.id == "us-premium")
        #expect(SpeechVoiceChoice.best(of: [voices[4]], picked: nil) == nil)
    }

    private func turn(_ recognizer: String, _ milliseconds: Int?) -> TurnTimings {
        var turn = TurnTimings(recognizer: recognizer, endOfSpeech: .seconds(10))
        turn.sent = .milliseconds(10_710)
        turn.firstAudio = milliseconds.map { .seconds(10) + .milliseconds($0) }
        return turn
    }

    @Test func mediansAreKeptPerRecognizer() {
        var log = TurnTimingLog()
        for time in [3_000, 1_000, nil, 2_000] {
            log.add(turn("SpeechTranscriber en-IN", time))
        }
        log.add(turn("DictationTranscriber en-IN", 1_000))
        log.add(turn("DictationTranscriber en-IN", 2_005))
        #expect(log.lines.prefix(3) == [
            "Median to first audio, SpeechTranscriber en-IN: 2.00 s (3)",
            "Median to first audio, DictationTranscriber en-IN: 1.50 s (2)",
            "DictationTranscriber en-IN: sent 0.71 s, first text -, first audio 2.01 s"
        ])
        for _ in 0..<100 {
            log.add(turn("SpeechTranscriber en-IN", 1))
        }
        #expect(log.turns.count == TurnTimingLog.limit)
    }
}

struct SpeechReservationTests {
    private func victim(_ reserved: [String], for wanted: String, pocketMode: String? = nil, inUse: [String] = []) -> String? {
        SpeechReservations.victim(reserved: reserved, wanted: wanted, pocketMode: pocketMode, inUse: inUse)
    }

    @Test func pocketModeTakesTheMeetingsPlaceAndNotTheOtherWayRound() {
        #expect(victim(["de_DE", "hi_IN"], for: "en_IN", pocketMode: "en_IN") == "de_DE")
        #expect(victim(["en_IN", "hi_IN"], for: "de_DE", pocketMode: "en-IN") == "hi_IN")
        #expect(victim(["en_IN"], for: "de_DE", pocketMode: "en_IN") == nil)
        #expect(victim(["en_IN", "en_US"], for: "de_DE") == nil, "it hasn't run yet, and could use either")
        #expect(victim(["en_US", "en_IN"], for: "de_DE", pocketMode: "en_IN") == "en_US", "it runs in the other")
    }

    @Test func aLanguageInUseIsKept() {
        #expect(victim(["de_DE", "hi_IN"], for: "en_IN", pocketMode: "en_IN", inUse: ["de-DE"]) == "hi_IN")
        #expect(victim(["de_DE"], for: "en_IN", pocketMode: "en_IN", inUse: ["de_DE"]) == nil)
        #expect(SpeechReservations.contains("en-IN", in: ["de_DE", "en_IN@rg=inzzzz"]))
    }
}
