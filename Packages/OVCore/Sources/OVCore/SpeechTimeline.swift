// OpenVision OC - SpeechTimeline.swift
// When each word of a spoken sentence is played (docs/fork/DECISIONS.md 119). The synthesizer reports
// every word's place in the text and in the sound; without that, the times are estimated from the
// text's length. EchoGuard compares what the microphone heard with it. Pure.

public struct SpeechTimeline: Sendable, Equatable {
    /// A word as the synthesizer reports it: its place in the text, in UTF-16 units, and when it begins.
    public struct Mark: Sendable, Equatable {
        public let location: Int
        public let length: Int
        public let start: Duration

        public init(location: Int, length: Int, start: Duration) {
            self.location = location
            self.length = length
            self.start = start
        }
    }

    struct Word: Sendable, Equatable {
        let normalized: String
        /// From the sentence's start.
        let start: Duration
    }

    /// UTF-16 units a second, for an estimate before the sentence's length is known.
    static let speakingRate = 15.0

    let words: [Word]
    /// No usable marks came.
    public let isEstimated: Bool

    /// `length` is how long the sentence's sound is, once all of it is rendered.
    public init(sentence: String, marks: [Mark] = [], length: Duration? = nil) {
        let found = WakePhraseMatcher.words(in: sentence)
        let marks = Self.areUsable(marks, in: sentence, wordCount: found.count, length: length) ? marks : []
        let total = max(sentence.utf16.count, 1)
        let rate = marks.isEmpty ? length.map { Double(total) / max($0.inSeconds, 0.1) } : nil
        isEstimated = marks.isEmpty
        words = found.map { word in
            let place = word.range.lowerBound.utf16Offset(in: sentence)
            // The word's own mark, or the last one before it and an estimate from there.
            let mark = marks.last { $0.location <= place }
            let isExact = mark.map { place < $0.location + $0.length } ?? false
            let rest = isExact ? 0 : Double(place - (mark?.location ?? 0)) / (rate ?? Self.speakingRate)
            return Word(normalized: word.normalized, start: (mark?.start ?? .zero) + .seconds(rest))
        }
    }

    /// Apple doesn't say what a mark's offset counts from, or in what unit. Marks that go back, end after
    /// the sound, or crowd into its first part were read wrongly: an estimate is better.
    private static func areUsable(_ marks: [Mark], in sentence: String, wordCount: Int, length: Duration?) -> Bool {
        guard let last = marks.last else { return false }
        guard zip(marks, marks.dropFirst()).allSatisfy({ $0.start <= $1.start && $0.location <= $1.location }) else {
            return false
        }
        guard let length else { return true }
        guard last.start <= length else { return false }
        let isWhole = last.location + last.length >= sentence.utf16.count - 2
        return !(isWhole && wordCount > 3 && last.start < length / 2)
    }
}

extension Duration {
    var inSeconds: Double {
        Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}
