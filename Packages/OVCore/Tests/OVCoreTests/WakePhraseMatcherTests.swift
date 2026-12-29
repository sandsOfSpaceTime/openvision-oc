// OpenVision OC - WakePhraseMatcherTests.swift
// Wake-phrase matching (docs/fork/PLAN.md section 12; docs/fork/DECISIONS.md 55): normalisation,
// a phrase split across partial results, a partial result the recognizer later revises, words after
// the phrase kept, the 2-second cooldown, and the hit and miss counters.

import OVCore
import Testing

struct WakePhraseMatcherTests {
    /// One transcript from the recognizer, at `seconds`, and the update it should give.
    struct Step: Sendable {
        let transcript: String
        let isFinal: Bool
        let seconds: Double
        let expected: WakePhraseMatcher.Update?

        static func partial(
            _ transcript: String, at seconds: Double, _ expected: WakePhraseMatcher.Update? = nil
        ) -> Step {
            Step(transcript: transcript, isFinal: false, seconds: seconds, expected: expected)
        }

        static func final(
            _ transcript: String, at seconds: Double, _ expected: WakePhraseMatcher.Update? = nil
        ) -> Step {
            Step(transcript: transcript, isFinal: true, seconds: seconds, expected: expected)
        }
    }

    struct Row: Sendable, CustomTestStringConvertible {
        let name: String
        var phrase = WakePhraseMatcher.defaultPhrase
        let steps: [Step]
        let hits: Int
        var misses = 0

        var testDescription: String {
            name
        }
    }

    static let rows: [Row] = [
        Row(
            name: "The phrase and a request in one breath",
            steps: [.final("Hey Jarvis, what time is it?", at: 0, .wake(request: "what time is it?"))],
            hits: 1
        ),
        Row(
            name: "Case and punctuation don't matter",
            steps: [.final("HEY, JARVIS!", at: 0, .wake(request: ""))],
            hits: 1
        ),
        Row(
            name: "Words run together still match",
            steps: [.final("heyjarvis what's up", at: 0, .wake(request: "what's up"))],
            hits: 1
        ),
        Row(
            name: "\"openclaw\" matches the phrase \"open claw\"",
            phrase: "open claw",
            steps: [.final("OpenClaw, status.", at: 0, .wake(request: "status."))],
            hits: 1
        ),
        Row(
            name: "\"open claw\" matches the phrase \"openclaw\"",
            phrase: "openclaw",
            steps: [.final("Open claw status", at: 0, .wake(request: "status"))],
            hits: 1
        ),
        Row(
            name: "Words before the phrase are dropped",
            steps: [.final("So, hey Jarvis turn on the lights", at: 0, .wake(request: "turn on the lights"))],
            hits: 1
        ),
        Row(
            name: "Symbols after the phrase stay in the request",
            steps: [.final("Hey Jarvis, \u{20B9}500 to Ravi", at: 0, .wake(request: "\u{20B9}500 to Ravi"))],
            hits: 1
        ),
        Row(
            name: "An apostrophe doesn't split a word",
            steps: [.final("Hey Jarvis' list", at: 0, .wake(request: "list"))],
            hits: 1
        ),
        Row(
            name: "The phrase split across partial results wakes once it is whole",
            steps: [
                .partial("Hey", at: 0),
                .partial("Hey Jar", at: 0.1),
                .partial("Hey Jarvis", at: 0.2, .wake(request: "")),
                .partial("Hey Jarvis what", at: 0.3, .request("what")),
                .partial("Hey Jarvis what time", at: 0.4, .request("what time")),
                .partial("Hey Jarvis what time", at: 0.5),
                .partial("Hey Jarvis what", at: 0.6, .request("what")),
                .final("Hey Jarvis, what time?", at: 0.7, .request("what time?"))
            ],
            hits: 1
        ),
        Row(
            name: "A partial result revised into the phrase wakes",
            steps: [
                .partial("A jar of", at: 0),
                .partial("Hey Jarvis", at: 0.4, .wake(request: "")),
                .final("Hey Jarvis", at: 0.8)
            ],
            hits: 1
        ),
        Row(
            name: "A revision that drops the phrase and brings it back doesn't wake again",
            steps: [
                .partial("Hey Jarvis play", at: 0, .wake(request: "play")),
                .partial("Hey Travis play", at: 0.5),
                .partial("Hey Jarvis play music", at: 3, .request("play music")),
                .final("Hey Jarvis, play music.", at: 3.5, .request("play music."))
            ],
            hits: 1
        ),
        Row(
            name: "The phrase said twice at once wakes once",
            steps: [.final("Hey Jarvis hey Jarvis", at: 0, .wake(request: ""))],
            hits: 1
        ),
        Row(
            name: "A second phrase in the same utterance after the cooldown wakes again",
            steps: [
                .partial("Hey Jarvis stop", at: 0, .wake(request: "stop")),
                .partial("Hey Jarvis stop now", at: 1, .request("stop now")),
                .partial("Hey Jarvis stop now hey Jarvis what time", at: 2.5, .wake(request: "what time")),
                .final("Hey Jarvis stop now hey Jarvis what time", at: 3)
            ],
            hits: 2
        ),
        Row(
            name: "A phrase first heard in the cooldown stays ignored as the utterance grows",
            steps: [
                .partial("Hey Jarvis stop", at: 0, .wake(request: "stop")),
                .partial("Hey Jarvis stop hey Jarvis", at: 1.5),
                .partial("Hey Jarvis stop hey Jarvis what time", at: 2.5, .request("stop what time"))
            ],
            hits: 1
        ),
        Row(
            name: "The cooldown: ignored at 1.9 s after a wake, heard again at 2.0 s",
            steps: [
                .final("Hey Jarvis", at: 0, .wake(request: "")),
                .final("Hey Jarvis", at: 1.9),
                .final("Hey Jarvis", at: 2.0, .wake(request: ""))
            ],
            hits: 2
        ),
        Row(
            name: "The cooldown runs from the last wake, not from an ignored phrase",
            steps: [
                .final("Hey Jarvis", at: 10, .wake(request: "")),
                .final("Hey Jarvis", at: 11.5),
                .final("Hey Jarvis", at: 12.5, .wake(request: ""))
            ],
            hits: 2
        ),
        Row(
            name: "The phrase must start and end on word boundaries",
            steps: [
                .final("They Jarvis", at: 0),
                .final("Hey Jarvisson", at: 5)
            ],
            hits: 0,
            misses: 1
        ),
        Row(
            name: "A miss: an utterance with the phrase's long word but not the phrase",
            steps: [
                .final("Jarvis, what's the weather?", at: 0),
                .partial("Hey there", at: 5),
                .final("Hey there", at: 6),
                .final("Hey Travis", at: 10)
            ],
            hits: 0,
            misses: 1
        ),
        Row(
            name: "A phrase ignored in the cooldown isn't a miss",
            steps: [
                .final("Hey Jarvis", at: 0, .wake(request: "")),
                .final("Hey Jarvis", at: 1)
            ],
            hits: 1,
            misses: 0
        ),
        Row(
            name: "A custom phrase",
            phrase: "OK Computer",
            steps: [
                .final("Hey Jarvis, lights", at: 0),
                .final("ok computer, lights", at: 1, .wake(request: "lights"))
            ],
            hits: 1,
            misses: 0
        )
    ]

    @Test("Wake-phrase matching", arguments: rows)
    func matching(row: Row) {
        var matcher = WakePhraseMatcher(phrase: row.phrase)
        for (index, step) in row.steps.enumerated() {
            let update = matcher.update(step.transcript, isFinal: step.isFinal, at: .seconds(step.seconds))
            #expect(update == step.expected, "step \(index): \"\(step.transcript)\"")
        }
        #expect(matcher.hits == row.hits)
        #expect(matcher.misses == row.misses)
    }

    @Test("The phrase's words, normalised; a phrase with no letters falls back to \"hey jarvis\"")
    func phrase() {
        #expect(WakePhraseMatcher().phraseWords == ["hey", "jarvis"])
        #expect(WakePhraseMatcher(phrase: "  Hey,  JARVIS! ").phraseWords == ["hey", "jarvis"])
        #expect(WakePhraseMatcher(phrase: "Open-Claw").phraseWords == ["open", "claw"])
        #expect(WakePhraseMatcher(phrase: "!!!").phraseWords == ["hey", "jarvis"])
        #expect(WakePhraseMatcher(phrase: "").phraseWords == ["hey", "jarvis"])
    }

    // MARK: The phrase in the middle of a request (decision 125)

    /// One request being captured: what each transcript leaves of it.
    private func capture(_ transcripts: [(String, Double)]) -> (request: String, hits: Int) {
        var matcher = WakePhraseMatcher()
        var request = ""
        for (index, step) in transcripts.enumerated() {
            let update = matcher.update(
                step.0, isFinal: false, at: .seconds(step.1), isCapturing: index > 0
            )
            switch update {
            case .wake(let words), .request(let words): request = words
            case nil: break
            }
        }
        return (request, matcher.hits)
    }

    @Test("Build 9.1, 12:59:25: 25 s of speech, the phrase again at the end, and nothing after it")
    func phraseAtTheEnd() {
        let captured = capture([
            ("Hey Jarvis", 0),
            ("Hey Jarvis plan a trip to Kerala", 5),
            ("Hey Jarvis plan a trip to Kerala with two days in Munnar", 12),
            ("Hey Jarvis plan a trip to Kerala with two days in Munnar hey Jarvis", 19)
        ])
        #expect(captured.request == "plan a trip to Kerala with two days in Munnar")
    }

    @Test("Build 9.1, 13:31:38: the phrase in the middle, and the request goes on")
    func phraseInTheMiddle() {
        let captured = capture([
            ("Hey Jarvis", 0),
            ("Hey Jarvis, plan a trip to Kerala,", 5),
            ("Hey Jarvis, plan a trip to Kerala, hey Jarvis, with two days in Munnar.", 28)
        ])
        #expect(captured.request == "plan a trip to Kerala, with two days in Munnar.")
    }

    @Test("Two repeats, one of them within the cooldown")
    func twoRepeats() {
        let captured = capture([
            ("Hey Jarvis what", 0),
            ("Hey Jarvis what hey Jarvis time", 1),
            ("Hey Jarvis what hey Jarvis time is hey Jarvis it", 4)
        ])
        #expect(captured.request == "what time is it")
    }

    @Test("Only the phrase, over and over, leaves nothing to send")
    func onlyThePhrase() {
        #expect(capture([("Hey Jarvis", 0), ("Hey Jarvis hey Jarvis", 3), ("Hey Jarvis hey Jarvis.", 4)]).request.isEmpty)
    }

    @Test("When the recognizer takes the first phrase back, the words after it stay")
    func firstPhraseTakenBack() {
        let captured = capture([
            ("Hey Jarvis play the news", 0),
            ("Hey Jarvis play the news hey Jarvis in Hindi", 5),
            ("Hey Travis play the news hey Jarvis in Hindi please", 6)
        ])
        #expect(captured.request == "play the news in Hindi please")
    }

    @Test("Text without the phrase, wherever it is")
    func withoutPhrase() {
        let matcher = WakePhraseMatcher()
        #expect(matcher.withoutPhrase("Hey Jarvis, and tomorrow?") == "and tomorrow?")
        #expect(matcher.withoutPhrase("And tomorrow? Hey Jarvis. In Pune") == "And tomorrow? In Pune")
        #expect(matcher.withoutPhrase("And tomorrow?") == "And tomorrow?")
        #expect(matcher.withoutPhrase("Hey Jarvis.").isEmpty)
    }
}
