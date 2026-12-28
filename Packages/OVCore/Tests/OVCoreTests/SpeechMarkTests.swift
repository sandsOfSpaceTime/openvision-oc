// OpenVision OC - SpeechMarkTests.swift
// Which words belong to speech that has just begun (docs/fork/DECISIONS.md 115).

import OVCore
import Testing

struct SpeechMarkTests {
    @Test func wordsHeardJustBeforeTheSpeechBelongToIt() {
        var mark = SpeechMark()
        mark.reset(to: 2)
        mark.heard(5, at: .seconds(1))
        mark.heard(6, at: .milliseconds(9_700))
        // Silero hears the speech at 10 s; its first word came 300 ms before.
        #expect(mark.words(before: .seconds(10)) == 5)
        mark.heard(8, at: .milliseconds(10_400))
        #expect(mark.words(before: .seconds(10)) == 5)
        #expect(mark.words(before: .seconds(12)) == 8)
    }

    @Test func eachWordKeepsTheTimeItWasFirstHeard() {
        var mark = SpeechMark()
        mark.reset(to: 2)
        mark.heard(3, at: .seconds(1))
        mark.heard(5, at: .seconds(2))
        // A revision takes a word back, and it comes again.
        mark.heard(4, at: .seconds(3))
        mark.heard(6, at: .seconds(4))
        #expect(mark.times(after: 2) == [.seconds(1), .seconds(2), .seconds(2), .seconds(4)])
        #expect(mark.times(after: 4) == [.seconds(2), .seconds(4)])
        #expect(mark.times(after: 9).isEmpty)
        mark.reset(to: 6)
        #expect(mark.times(after: 6).isEmpty)
    }

    @Test func withNothingHeardItIsWhereItWasReset() {
        var mark = SpeechMark()
        #expect(mark.words(before: .seconds(3)) == 0)
        mark.heard(4, at: .seconds(1))
        mark.reset(to: 4)
        #expect(mark.words(before: .milliseconds(100)) == 4)
        #expect(mark.words(before: .seconds(3)) == 4)
    }
}
