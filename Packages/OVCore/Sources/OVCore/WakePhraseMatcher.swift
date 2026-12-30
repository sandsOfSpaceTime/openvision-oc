// OpenVision OC - WakePhraseMatcher.swift
// The wake phrase (docs/fork/PLAN.md sections 7 and 12; docs/fork/DECISIONS.md 55): matched on
// normalised words in the on-device recognizer's partial and revised transcripts, with the words
// said after it kept as the start of the request, a 2-second cooldown, and counters for
// Diagnostics. Pure: the time of each transcript comes in as a parameter.

/// Finds the wake phrase in one utterance's transcript as the recognizer revises it.
///
/// - Words are compared lowercased, with letters and digits only: apostrophes are dropped and
///   other punctuation separates words. The phrase matches a run of words whose letters, joined,
///   equal the phrase's, so "Hey, Jarvis!" and "heyjarvis" match "hey jarvis", and "open claw"
///   matches "openclaw".
/// - Each update carries the utterance's whole transcript so far, replacing the last one. An
///   occurrence already seen in the utterance never wakes again, even when a revision drops the
///   phrase and brings it back. `isFinal` ends the utterance.
/// - After a wake, the phrase is ignored for `cooldown`, so a repeated word doesn't wake twice.
/// - The phrase is never part of a request. Said again while the request is being captured, it is left
///   out, and the words before it stay (docs/fork/DECISIONS.md 125).
public struct WakePhraseMatcher: Sendable {
    public static let defaultPhrase = "hey jarvis"
    public static let cooldown = Duration.seconds(2)
    /// Phrase words at least this long count toward a miss.
    static let missWordLength = 4

    public enum Update: Sendable, Equatable {
        /// The phrase was heard. `request` is what followed it in the same utterance so far; while a
        /// request is being captured, what followed the phrase that began it.
        case wake(request: String)
        /// After a wake, the same utterance grew or was revised: the request is now this.
        case request(String)
    }

    /// The phrase, as normalised words.
    public let phraseWords: [String]
    /// Wakes so far.
    public private(set) var hits = 0
    /// Utterances that ended without the phrase but with one of its words of 4 or more letters,
    /// such as "Jarvis, what time is it?": a sign the recognizer misheard the phrase.
    public private(set) var misses = 0

    private let joinedPhrase: String
    private var lastWake: Duration?
    /// Occurrences already handled in this utterance; it never goes down until the utterance ends.
    private var seenOccurrences = 0
    /// The occurrence that woke in this utterance, and the word index just after it.
    private var wake: (occurrence: Int, wordEnd: Int)?
    private var lastRequest: String?

    /// - Parameter phrase: falls back to "hey jarvis" when it has no letters or digits.
    public init(phrase: String = Self.defaultPhrase) {
        var words = Self.words(in: phrase).map(\.normalized)
        if words.isEmpty {
            words = Self.words(in: Self.defaultPhrase).map(\.normalized)
        }
        phraseWords = words
        joinedPhrase = words.joined()
    }

    /// Takes the utterance's whole transcript so far, at `time` on a monotonic clock.
    ///
    /// `ignoresWake`: the app itself is saying the phrase, so new occurrences are taken as heard, without
    /// a wake, a hit or a cooldown.
    ///
    /// `isCapturing`: a request is being captured, so the phrase said again doesn't start another.
    public mutating func update(
        _ transcript: String, isFinal: Bool, at time: Duration, ignoresWake: Bool = false, isCapturing: Bool = false
    ) -> Update? {
        let words = Self.words(in: transcript)
        let occurrences = occurrences(in: words)
        var update: Update?
        var hasWoken = false
        if ignoresWake {
            seenOccurrences = max(seenOccurrences, occurrences.count)
        } else if occurrences.count > seenOccurrences {
            for index in seenOccurrences..<occurrences.count {
                if let lastWake, time - lastWake < Self.cooldown {
                    continue
                }
                lastWake = time
                hits += 1
                if !isCapturing {
                    wake = (index, occurrences[index].upperBound)
                }
                hasWoken = true
            }
        }
        if let current = wake {
            let wordEnd = wordEnd(of: current, in: occurrences)
            wake = (current.occurrence, wordEnd)
            let request = Self.request(in: transcript, words: words, after: wordEnd, without: occurrences)
            if hasWoken {
                update = .wake(request: request)
            } else if request != lastRequest {
                update = .request(request)
            }
            lastRequest = request
        } else if hasWoken {
            // The request began without the phrase: only the caller knows where.
            update = .wake(request: "")
        }
        seenOccurrences = max(seenOccurrences, occurrences.count)
        if isFinal {
            let heardWord = words.contains { word in
                word.normalized.count >= Self.missWordLength && phraseWords.contains(word.normalized)
            }
            if seenOccurrences == 0, heardWord {
                misses += 1
            }
            seenOccurrences = 0
            wake = nil
            lastRequest = nil
        }
        return update
    }

    /// Whether the phrase is in `text`.
    public func isIn(_ text: String) -> Bool {
        !occurrences(in: Self.words(in: text)).isEmpty
    }

    /// `text` without the phrase, wherever it is.
    public func withoutPhrase(_ text: String) -> String {
        let words = Self.words(in: text)
        let occurrences = occurrences(in: words)
        guard !occurrences.isEmpty else { return text }
        return Self.request(in: text, words: words, after: 0, without: occurrences)
    }

    // MARK: Words

    struct Word {
        let normalized: String
        let range: Range<String.Index>
    }

    /// The transcript's words: runs of letters, digits and apostrophes, lowercased, with the
    /// apostrophes dropped.
    static func words(in text: String) -> [Word] {
        var result: [Word] = []
        var start: String.Index?
        var normalized = ""
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            if character.isLetter || character.isNumber || apostrophes.contains(character) {
                if start == nil {
                    start = index
                }
                if !apostrophes.contains(character) {
                    normalized += character.lowercased()
                }
            } else if let wordStart = start {
                if !normalized.isEmpty {
                    result.append(Word(normalized: normalized, range: wordStart..<index))
                }
                start = nil
                normalized = ""
            }
            index = text.index(after: index)
        }
        if let wordStart = start, !normalized.isEmpty {
            result.append(Word(normalized: normalized, range: wordStart..<text.endIndex))
        }
        return result
    }

    private static let apostrophes: Set<Character> = ["'", "\u{2019}", "\u{2018}", "\u{02BC}"]

    /// The phrase's occurrences, as word index ranges, in order and not overlapping.
    private func occurrences(in words: [Word]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var start = 0
        while start < words.count {
            var joined = ""
            var end = start
            var found = false
            while end < words.count {
                joined += words[end].normalized
                end += 1
                if joined == joinedPhrase {
                    found = true
                    break
                }
                if !joinedPhrase.hasPrefix(joined) {
                    break
                }
            }
            if found {
                result.append(start..<end)
                start = end
            } else {
                start += 1
            }
        }
        return result
    }

    /// The word index just after the phrase that began the request. A revision can take a phrase back, and
    /// the ones after it then move up: the phrase is the one in its old place, or none.
    private func wordEnd(of wake: (occurrence: Int, wordEnd: Int), in occurrences: [Range<Int>]) -> Int {
        if occurrences.count >= seenOccurrences, wake.occurrence < occurrences.count {
            return occurrences[wake.occurrence].upperBound
        }
        return occurrences.map(\.upperBound).first { abs($0 - wake.wordEnd) <= phraseWords.count } ?? wake.wordEnd
    }

    /// The original text from word `start` on, without the phrases in it and the punctuation and spaces
    /// after each.
    private static func request(
        in transcript: String, words: [Word], after start: Int, without phrases: [Range<Int>]
    ) -> String {
        guard start <= words.count else { return "" }
        var parts: [String] = []
        var from = start == 0 ? transcript.startIndex : words[start - 1].range.upperBound
        for phrase in phrases where phrase.lowerBound >= start {
            parts.append(String(transcript[from..<words[phrase.lowerBound].range.lowerBound]).trimmingSeparators())
            from = words[phrase.upperBound - 1].range.upperBound
        }
        parts.append(String(transcript[from...]).trimmingSeparators())
        return parts.filter { !$0.isEmpty }.joined(separator: " ")
    }
}

extension String {
    /// Drops leading whitespace and punctuation, such as the comma in "Hey Jarvis, what time is
    /// it?", and trailing whitespace. Symbols such as "₹" stay.
    fileprivate func trimmingSeparators() -> String {
        let start = firstIndex { !$0.isWhitespace && !$0.isPunctuation } ?? endIndex
        var end = endIndex
        while end > start, self[index(before: end)].isWhitespace {
            end = index(before: end)
        }
        return String(self[start..<end])
    }
}
