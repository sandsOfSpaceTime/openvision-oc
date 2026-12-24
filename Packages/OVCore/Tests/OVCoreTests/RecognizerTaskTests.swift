// OpenVision OC - RecognizerTaskTests.swift
// The wake phrase with pieces shaped like SFSpeechRecognizer's (docs/fork/DECISIONS.md 114): each task
// is one phrase that keeps growing, a new task starts before the old one's final comes, and after a
// pause a task's text can start over. Reproduces build 7.3's one wake per start.

import OVCore
import Testing

/// What Pocket mode does with the recognizer's pieces, without its timers.
private struct Listener {
    var transcript = UtteranceTranscript()
    var matcher = WakePhraseMatcher()
    var request: String?

    mutating func hear(_ text: String, from start: Int, to end: Int, final: Bool = false) {
        guard transcript.add(.init(
            text: text, start: .milliseconds(start), end: .milliseconds(end), isFinal: final
        )) else { return }
        switch matcher.update(transcript.text, isFinal: false, at: .milliseconds(end)) {
        case .wake(let words), .request(let words): request = words
        case nil: break
        }
    }

    mutating func endUtterance(at time: Int) {
        _ = matcher.update(transcript.text, isFinal: true, at: .milliseconds(time), ignoresWake: true)
        transcript.startNew(at: .milliseconds(time))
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
        listener.hear("what time is it", from: 1_000, to: 2_500)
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
        listener.hear("Hey Jarvis", from: 1_500, to: 9_000)
        #expect(listener.matcher.hits == 2)
    }
}
