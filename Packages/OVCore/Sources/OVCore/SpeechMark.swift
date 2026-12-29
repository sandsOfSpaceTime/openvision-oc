// OpenVision OC - SpeechMark.swift
// Which words of an utterance belong to speech that has just begun (docs/fork/PLAN.md section 7;
// docs/fork/DECISIONS.md 115). The recognizer can have the first words before Silero says that
// somebody is speaking, so counting from Silero's moment loses them. Pure: the time comes in.

/// Remembers how many words had been heard, and when.
public struct SpeechMark: Sendable, Equatable {
    /// Words that came this long before Silero heard the speech still belong to it.
    public static let lead = Duration.seconds(1)

    private struct Count: Sendable, Equatable {
        let time: Duration
        let words: Int
    }

    private var base = 0
    private var counts: [Count] = []
    /// When each word after `base` was first heard.
    private var times: [Duration] = []

    public init() {}

    /// Words up to `count` are behind us.
    public mutating func reset(to count: Int) {
        base = count
        counts = []
        times = []
    }

    /// The utterance now has `count` words.
    public mutating func heard(_ count: Int, at time: Duration) {
        // Only the last count from before the lead is ever asked for.
        while counts.count > 1, counts[1].time <= time - Self.lead * 4 {
            counts.removeFirst()
        }
        counts.append(Count(time: time, words: count))
        while times.count < count - base {
            times.append(time)
        }
    }

    /// When each word after the first `count` was first heard.
    public func times(after count: Int) -> [Duration] {
        Array(times.dropFirst(max(0, count - base)))
    }

    /// How many words came before the speech that began at `time`.
    public func words(before time: Duration) -> Int {
        max(base, counts.last { $0.time <= time - Self.lead }?.words ?? base)
    }
}
