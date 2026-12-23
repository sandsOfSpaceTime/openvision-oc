// OpenVision OC - TurnTimings.swift
// How long each voice request took, stage by stage (docs/fork/PLAN.md sections 7 and 12, D7): from
// the end of speech to sent, the first text from the agent and the first audio, with the recognizer
// that heard it, so two recognizers can be compared. Times and names only, never what was said.

/// One request's times, on the app's monotonic clock.
public struct TurnTimings: Sendable, Equatable {
    /// The recognizer and its locale, such as "SpeechTranscriber en-IN".
    public let recognizer: String
    public let endOfSpeech: Duration
    public var sent: Duration?
    public var firstDelta: Duration?
    public var firstAudio: Duration?

    public init(recognizer: String, endOfSpeech: Duration) {
        self.recognizer = recognizer
        self.endOfSpeech = endOfSpeech
    }

    /// From the end of speech to the first audio: what D7 measures.
    public var total: Duration? {
        firstAudio.map { $0 - endOfSpeech }
    }

    /// Such as "SpeechTranscriber en-IN: sent 0.71 s, first text 1.50 s, first audio 2.10 s".
    public var summary: String {
        let stages = [("sent", sent), ("first text", firstDelta), ("first audio", firstAudio)]
        let parts = stages.map { name, time in
            "\(name) \(time.map { ($0 - endOfSpeech).secondsText } ?? "-")"
        }
        return "\(recognizer): \(parts.joined(separator: ", "))"
    }
}

/// The last requests' times, oldest first.
public struct TurnTimingLog: Sendable, Equatable {
    public static let limit = 40

    public private(set) var turns: [TurnTimings] = []

    public init() {}

    public mutating func add(_ turn: TurnTimings) {
        turns.append(turn)
        if turns.count > Self.limit {
            turns.removeFirst(turns.count - Self.limit)
        }
    }

    /// The median from the end of speech to the first audio, per recognizer, in the order first used.
    public var medians: [(recognizer: String, median: Duration, count: Int)] {
        var names: [String] = []
        for turn in turns where turn.total != nil && !names.contains(turn.recognizer) {
            names.append(turn.recognizer)
        }
        return names.compactMap { name in
            let totals = turns.filter { $0.recognizer == name }.compactMap(\.total).sorted()
            guard !totals.isEmpty else { return nil }
            let middle = totals.count / 2
            let median = totals.count.isMultiple(of: 2) ? (totals[middle - 1] + totals[middle]) / 2 : totals[middle]
            return (name, median, totals.count)
        }
    }

    /// For Diagnostics and its export: the medians, then each request, newest first.
    public var lines: [String] {
        let medians = medians.map { "Median to first audio, \($0.recognizer): \($0.median.secondsText) (\($0.count))" }
        return medians + turns.reversed().map(\.summary)
    }
}

extension Duration {
    /// Such as "0.71 s". Without String(format:), so it's the same in every locale.
    public var secondsText: String {
        let (seconds, attoseconds) = components
        let milliseconds = seconds * 1_000 + attoseconds / 1_000_000_000_000_000
        let hundredths = (abs(milliseconds) + 5) / 10
        let fraction = hundredths % 100
        return "\(milliseconds < 0 ? "-" : "")\(hundredths / 100).\(fraction < 10 ? "0" : "")\(fraction) s"
    }
}
