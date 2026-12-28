// OpenVision OC - RecognizerTaskTests.swift
// The wake phrase with pieces shaped like SFSpeechRecognizer's (docs/fork/DECISIONS.md 114): each task
// is one phrase that keeps growing, a new task starts before the old one's final comes, and after a
// pause a task's text can start over. The first five reproduce build 7.3's one wake per start.

import OVCore
import Testing

/// What Pocket mode does with the recognizer's pieces, without its timers.
private struct Listener {
    var transcript = UtteranceTranscript()
    var matcher = WakePhraseMatcher()
    var request: String?

    mutating func hear(_ text: String, task: Int = 1, from start: Int, to end: Int, final: Bool = false) {
        guard transcript.add(.init(
            text: text, start: .milliseconds(start), end: .milliseconds(end), isFinal: final,
            task: task, canStartOver: true
        )) else { return }
        switch matcher.update(transcript.text, isFinal: false, at: .milliseconds(end)) {
        case .wake(let words), .request(let words): request = words
        case nil: break
        }
    }

    mutating func endUtterance(at time: Int, next task: Int? = nil) {
        _ = matcher.update(transcript.text, isFinal: true, at: .milliseconds(time), ignoresWake: true)
        transcript.startNew(at: .milliseconds(time), task: task)
        request = nil
    }
}

struct RecognizerTaskTests {
    @Test func theWakePhraseWorksAgainWhenTheTextStartsOver() {
        var listener = Listener()
        listener.hear("Hey Jarvis what time is it", from: 0, to: 2_000)
        #expect(listener.request == "what time is it")
        listener.endUtterance(at: 3_000)
        // The same task, after a pause: only the new words.
        listener.hear("Hey Jarvis", from: 0, to: 9_000)
        #expect(listener.matcher.hits == 2)
    }

    @Test func aLateFinalLeavesTheNextTasksWords() {
        var listener = Listener()
        listener.hear("Hey Jarvis", from: 0, to: 900)
        // Handed over: the second task has words before the first one's final comes.
        listener.hear("what time is it", task: 2, from: 1_000, to: 2_500)
        listener.hear("Hey Jarvis.", from: 0, to: 1_000, final: true)
        #expect(listener.transcript.text == "Hey Jarvis. what time is it")
        #expect(listener.request == "what time is it")
    }

    @Test func aFinalWithoutWordsKeepsTheRequest() {
        var listener = Listener()
        listener.hear("Hey Jarvis what time is it", from: 0, to: 2_000)
        listener.hear("", from: 0, to: 2_200, final: true)
        #expect(listener.request == "what time is it")
    }

    @Test func aRequestAfterAPauseKeepsAllItsWords() {
        var listener = Listener()
        listener.hear("Hey Jarvis", from: 0, to: 900)
        listener.hear("what time", from: 0, to: 3_200)
        #expect(listener.request == "what time")
    }

    @Test func wordsCountedInOneTaskAreNotDroppedFromTheNext() {
        var listener = Listener()
        listener.hear("Hey Jarvis", from: 0, to: 900)
        // The second task starts at the end of the request, and the first one's final never comes.
        listener.endUtterance(at: 2_000)
        listener.hear("Hey Jarvis", task: 2, from: 1_500, to: 9_000)
        #expect(listener.matcher.hits == 2)
    }

    @Test func fiveWakesInARowEachAcrossTwoTasks() {
        var listener = Listener()
        for turn in 0..<5 {
            let start = turn * 20_000
            let task = turn * 2 + 1
            listener.hear("Hey", task: task, from: start, to: start + 400)
            listener.hear("Hey Jarvis", task: task, from: start, to: start + 900)
            listener.hear("what time", task: task + 1, from: start + 1_000, to: start + 1_800)
            listener.hear("Hey Jarvis.", task: task, from: start, to: start + 1_000, final: true)
            listener.hear("what time is it", task: task + 1, from: start + 1_000, to: start + 2_500)
            #expect(listener.matcher.hits == turn + 1)
            #expect(listener.request == "what time is it")
            listener.endUtterance(at: start + 3_000, next: task + 2)
            // Too late to matter.
            listener.hear("What time is it?", task: task + 1, from: start + 1_000, to: start + 2_900, final: true)
            #expect(listener.transcript.text.isEmpty)
        }
    }

    @Test func aFinalWithTheWholePhraseReplacesWhatStartedOver() {
        var listener = Listener()
        listener.hear("Hey Jarvis remind me", from: 0, to: 1_500)
        listener.hear("to call", from: 0, to: 4_000)
        #expect(listener.request == "remind me to call")
        listener.hear("Hey Jarvis, remind me to call.", from: 0, to: 4_500, final: true)
        #expect(listener.transcript.text == "Hey Jarvis, remind me to call.")
        #expect(listener.request == "remind me to call.")
    }

    @Test func aRevisionIsNotAStartOver() {
        var listener = Listener()
        listener.hear("Hey Jarvis what time", from: 0, to: 1_000)
        listener.hear("Hey Jarvis what time is it", from: 0, to: 3_000)
        listener.hear("Hey Jarvis what's the time", from: 0, to: 4_500)
        #expect(listener.request == "what's the time")
        // Right after the last words, even other words are a revision.
        listener.hear("Heyjarvis tell me", from: 0, to: 4_900)
        #expect(listener.transcript.text == "Heyjarvis tell me")
    }
}
