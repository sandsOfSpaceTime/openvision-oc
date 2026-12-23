// OpenVision OC - UtteranceTranscript.swift
// What the on-device recognizer has heard since the last utterance ended (docs/fork/PLAN.md section
// 7). Speech analysis reports phrases with their place in the audio: each is revised until it's
// final, and one can still be revised, or finished, after the app has moved on to the next
// utterance. Pure: the audio's time comes in with each phrase.

/// Joins the recognizer's phrases into one utterance, and starts a new one on request.
///
/// `startNew` cuts the audio there. A phrase that ended before the cut is dropped, so "Hey Jarvis,
/// what time is it?" can't wake again when its final comes after it was sent; one that crosses the
/// cut loses the words already heard.
public struct UtteranceTranscript: Sendable, Equatable {
    /// One phrase, or a revision of the last one.
    public struct Piece: Sendable, Equatable {
        public let text: String
        /// Where it is in the audio fed to the recognizer.
        public let start: Duration
        public let end: Duration
        /// False while the recognizer may still revise it.
        public let isFinal: Bool

        public init(text: String, start: Duration, end: Duration, isFinal: Bool) {
            self.text = text
            self.start = start
            self.end = end
            self.isFinal = isFinal
        }
    }

    private var finals: [String] = []
    private var tail = ""
    private var cut = Duration.zero
    /// Words of the phrase that was still open at the cut.
    private var staleWords = 0

    public init() {}

    /// The utterance so far.
    public var text: String {
        (finals + [tail]).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// True when nothing in `text` can still be revised.
    public var isSettled: Bool {
        tail.isEmpty
    }

    public var wordCount: Int {
        WakePhraseMatcher.words(in: text).count
    }

    /// The text after its first `count` words.
    public func text(afterWords count: Int) -> String {
        Self.dropWords(count, from: text)
    }

    /// Takes a phrase or a revision. Returns whether `text` changed.
    @discardableResult
    public mutating func add(_ piece: Piece) -> Bool {
        let before = text
        var heard = piece.text
        if piece.end <= cut {
            heard = ""
        } else if piece.start < cut {
            heard = Self.dropWords(staleWords, from: heard)
        }
        if piece.isFinal {
            staleWords = 0
        } else if piece.end <= cut {
            // A late revision of the old phrase: how many of its words to drop from the next one.
            staleWords = WakePhraseMatcher.words(in: piece.text).count
        }
        heard = heard.trimmingEdges()
        if piece.isFinal {
            if !heard.isEmpty {
                finals.append(heard)
            }
            tail = ""
        } else {
            tail = heard
        }
        return text != before
    }

    /// Ends the utterance at `time`, how much audio has been fed so far.
    public mutating func startNew(at time: Duration) {
        staleWords += WakePhraseMatcher.words(in: tail).count
        finals = []
        tail = ""
        cut = max(cut, time)
    }

    private static func dropWords(_ count: Int, from text: String) -> String {
        guard count > 0 else { return text }
        let words = WakePhraseMatcher.words(in: text)
        guard count < words.count else { return "" }
        return String(text[words[count].range.lowerBound...])
    }
}

extension String {
    /// Without the spaces and newlines at either end.
    func trimmingEdges() -> String {
        var rest = self[...]
        while rest.first?.isWhitespace == true {
            rest.removeFirst()
        }
        while rest.last?.isWhitespace == true {
            rest.removeLast()
        }
        return String(rest)
    }
}
