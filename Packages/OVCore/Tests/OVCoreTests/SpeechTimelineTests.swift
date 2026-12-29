// OpenVision OC - SpeechTimelineTests.swift
// When each spoken word is played (docs/fork/DECISIONS.md 119): from the synthesizer's marks, and
// estimated when there are none or they can't be right.

@testable import OVCore
import Testing

struct SpeechTimelineTests {
    private typealias Mark = SpeechTimeline.Mark
    private let sentence = "It's nine. Your day is clear"

    /// A mark for every word, its punctuation included, `step` apart.
    private func marks(_ step: Duration) -> [Mark] {
        [(0, 4), (5, 5), (11, 4), (16, 3), (20, 2), (23, 5)].enumerated().map { index, place in
            Mark(location: place.0, length: place.1, start: step * index)
        }
    }

    @Test func marksGiveEachWordItsTime() {
        let timeline = SpeechTimeline(sentence: sentence, marks: marks(.milliseconds(400)), length: .milliseconds(2_600))
        #expect(!timeline.isEstimated)
        #expect(timeline.words.map(\.normalized) == ["its", "nine", "your", "day", "is", "clear"])
        #expect(timeline.words.map(\.start) == (0..<6).map { .milliseconds(400 * $0) })
    }

    @Test func placesAreCountedInUTF16() {
        let marks = [Mark(location: 0, length: 2, start: .zero), Mark(location: 3, length: 4, start: .seconds(1))]
        let timeline = SpeechTimeline(sentence: "😀 fine", marks: marks)
        #expect(timeline.words.map(\.start) == [.seconds(1)])
    }

    @Test func wordsAfterTheLastMarkAreEstimatedFromIt() {
        let timeline = SpeechTimeline(sentence: sentence, marks: Array(marks(.seconds(1)).prefix(2)))
        #expect(timeline.words[1].start == .seconds(1))
        #expect(timeline.words[2].start > .seconds(1))
        #expect(timeline.words[2].start < .seconds(2))
    }

    @Test func withoutMarksTheLengthSpreadsTheWords() {
        let unknown = SpeechTimeline(sentence: sentence)
        #expect(unknown.isEstimated)
        #expect(unknown.words.first?.start == .zero)
        let known = SpeechTimeline(sentence: sentence, length: .seconds(28))
        #expect(known.words.last?.start == .seconds(23))
    }

    @Test func marksThatCannotBeRightAreIgnored() {
        let length = Duration.milliseconds(2_600)
        // Counted in another unit, they end in the first quarter.
        #expect(SpeechTimeline(sentence: sentence, marks: marks(.milliseconds(100)), length: length).isEstimated)
        // Or after the sound.
        #expect(SpeechTimeline(sentence: sentence, marks: marks(.milliseconds(1_600)), length: length).isEstimated)
        // Counted from the start of a part of the sound.
        var restarted = marks(.milliseconds(400))
        restarted[3] = Mark(location: 16, length: 3, start: .zero)
        #expect(SpeechTimeline(sentence: sentence, marks: restarted, length: length).isEstimated)
    }
}
