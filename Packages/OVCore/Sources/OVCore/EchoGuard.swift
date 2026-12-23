// OpenVision OC - EchoGuard.swift
// Keeps a reply from interrupting itself (docs/fork/PLAN.md section 7): voice processing removes the
// app's own voice from the microphone, and this is the backstop for what gets through. It knows the
// sentence being spoken, and for a moment the one before it, because the recognizer hears late.

/// Whether words heard while a reply plays could be the reply itself.
public struct EchoGuard: Sendable {
    /// How long a sentence still counts after it was spoken.
    public static let lag = Duration.milliseconds(1_500)

    private struct Spoken: Sendable {
        let text: String
        let words: Set<String>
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
        spoken.removeAll { !Self.isAudible($0, at: time) }
        spoken.append(Spoken(
            text: sentence, words: Set(WakePhraseMatcher.words(in: sentence).map(\.normalized)), end: nil
        ))
    }

    /// The app stopped speaking, or the sentence is over.
    public mutating func ended(at time: Duration) {
        for index in spoken.indices where spoken[index].end == nil {
            spoken[index].end = time
        }
    }

    /// True when every word of `heard` is in what is being spoken. False when nothing was heard.
    public func isEcho(_ heard: String, at time: Duration) -> Bool {
        let words = WakePhraseMatcher.words(in: heard).map(\.normalized)
        guard !words.isEmpty else { return false }
        let audible = audible(at: time).reduce(into: Set<String>()) { $0.formUnion($1.words) }
        return words.allSatisfy(audible.contains)
    }

    /// True while the wake phrase is in what is being spoken: hearing it then isn't a request.
    public func isSpeakingWakePhrase(at time: Duration) -> Bool {
        phrase.isIn(audible(at: time).map(\.text).joined(separator: " "))
    }

    private func audible(at time: Duration) -> [Spoken] {
        spoken.filter { Self.isAudible($0, at: time) }
    }

    private static func isAudible(_ spoken: Spoken, at time: Duration) -> Bool {
        spoken.end.map { time - $0 < lag } ?? true
    }
}
