// OpenVision OC - EchoGuard.swift
// Keeps a reply from interrupting itself (docs/fork/PLAN.md section 7): voice processing removes the
// app's own voice from the microphone, and this is the backstop for what gets through. It knows the
// sentences being spoken and when each word of them is played, because the recognizer hears late.

/// Whether words heard while a reply plays could be the reply itself.
public struct EchoGuard: Sendable {
    /// How long a sentence, or a word, still counts after it was spoken.
    public static let lag = Duration.milliseconds(1_500)
    /// Sentences are remembered this long, for words that were heard while they played.
    static let memory = Duration.seconds(30)
    /// How far off a word's time can be: when the synthesizer gave it, and when it is an estimate.
    static let slack = Duration.milliseconds(300)
    static let estimateSlack = Duration.seconds(1)

    private struct Spoken: Sendable {
        let text: String
        let words: Set<String>
        var timeline: SpeechTimeline
        var start: Duration
        var end: Duration?
    }

    private let phrase: WakePhraseMatcher
    private var spoken: [Spoken] = []

    public init(phrase: String) {
        self.phrase = WakePhraseMatcher(phrase: phrase)
    }

    /// The app starts speaking `sentence`.
    public mutating func started(_ sentence: String, at time: Duration) {
        ended(at: time)
        spoken.removeAll { $0.end.map { time - $0 > Self.memory } ?? false }
        let timeline = SpeechTimeline(sentence: sentence)
        spoken.append(Spoken(
            text: sentence, words: Set(timeline.words.map(\.normalized)), timeline: timeline, start: time, end: nil
        ))
    }

    /// The player is at `position` in the sentence that started last.
    public mutating func played(_ timeline: SpeechTimeline, position: Duration, at time: Duration) {
        guard let index = spoken.indices.last, spoken[index].end == nil else { return }
        spoken[index].timeline = timeline
        spoken[index].start = time - position
    }

    /// The app stopped speaking, or the sentence is over.
    public mutating func ended(at time: Duration) {
        for index in spoken.indices where spoken[index].end == nil {
            spoken[index].end = time
        }
    }

    /// True when every word of `heard` is in what is being spoken. False when nothing was heard.
    public func isEcho(_ heard: String, at time: Duration) -> Bool {
        isEcho(heard, heardAt: [time])
    }

    /// The same, with the time each word was heard. Words after the last time were heard then too.
    public func isEcho(_ heard: String, heardAt times: [Duration]) -> Bool {
        let words = Self.timed(heard, times)
        guard !words.isEmpty else { return false }
        return words.allSatisfy { word in
            spoken.contains { Self.isAudible($0, at: word.time) && $0.words.contains(word.text) }
        }
    }

    /// How many words at the start of `heard` were being played when they were heard, in the same order.
    /// What comes after the first word that wasn't is all yours.
    public func leadingEcho(in heard: String, heardAt times: [Duration]) -> Int {
        let played = spoken.flatMap { sentence in
            let slack = sentence.timeline.isEstimated ? Self.estimateSlack : Self.slack
            return sentence.timeline.words.map { (text: $0.normalized, time: sentence.start + $0.start, slack: slack) }
                // Cut off before its turn came.
                .filter { word in sentence.end.map { word.time <= $0 } ?? true }
        }
        var count = 0
        // The earliest place where the words so far can end.
        var place = -1
        for word in Self.timed(heard, times) {
            let next = played.indices.first { index in
                index > place && played[index].text == word.text
                    && word.time >= played[index].time - played[index].slack
                    && word.time <= played[index].time + Self.lag + played[index].slack
            }
            guard let next else { break }
            place = next
            count += 1
        }
        return count
    }

    /// True while the wake phrase is in what is being spoken: hearing it then isn't a request.
    public func isSpeakingWakePhrase(at time: Duration) -> Bool {
        phrase.isIn(spoken.filter { Self.isAudible($0, at: time) }.map(\.text).joined(separator: " "))
    }

    private static func timed(_ heard: String, _ times: [Duration]) -> [(text: String, time: Duration)] {
        WakePhraseMatcher.words(in: heard).enumerated().compactMap { index, word in
            (index < times.count ? times[index] : times.last).map { (word.normalized, $0) }
        }
    }

    private static func isAudible(_ spoken: Spoken, at time: Duration) -> Bool {
        time >= spoken.start - slack && spoken.end.map { time - $0 < lag } ?? true
    }
}
