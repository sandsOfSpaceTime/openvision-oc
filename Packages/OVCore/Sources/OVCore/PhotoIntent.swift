// OpenVision OC - PhotoIntent.swift
// Which requests need a photo (docs/fork/PLAN.md section 8; docs/fork/DECISIONS.md 127).

/// Finds the photo phrases in a request, as whole words.
public struct PhotoIntent: Sendable, Equatable {
    /// Upstream's phrases.
    public static let builtIn = [
        "take a photo", "take a picture", "take photo", "take picture", "capture a photo", "capture photo",
        "snap a photo", "snap a picture", "what do you see", "what are you looking at", "look at this",
        "what's in front of me", "describe what you see", "what is this", "what am I looking at", "can you see"
    ]
    /// Your own list, until you change it.
    public static let defaultList = "read this"
    /// These begin other questions too, such as "what is this week's weather" or "read this message
    /// aloud", so they count only as a request's last words.
    static let onlyAtTheEnd = ["what is this", "can you see", "read this"]

    private struct Phrase: Sendable, Equatable {
        let words: [String]
        let isOnlyAtTheEnd: Bool
    }

    private let phrases: [Phrase]

    /// - Parameter list: More phrases, separated by commas.
    public init(list: String = Self.defaultList) {
        let ends = Set(Self.onlyAtTheEnd.map(Self.words))
        let own = list.split(separator: ",").map(String.init)
        phrases = (Self.builtIn + own).map(Self.words).filter { !$0.isEmpty }.map {
            Phrase(words: $0, isOnlyAtTheEnd: ends.contains($0))
        }
    }

    public func matches(_ request: String) -> Bool {
        let said = Self.words(request)
        return phrases.contains { phrase in
            let count = phrase.words.count
            guard said.count >= count else { return false }
            if phrase.isOnlyAtTheEnd { return said.suffix(count).elementsEqual(phrase.words) }
            return (0...(said.count - count)).contains { said[$0..<($0 + count)].elementsEqual(phrase.words) }
        }
    }

    private static func words(_ text: String) -> [String] {
        WakePhraseMatcher.words(in: text).map(\.normalized)
    }
}
