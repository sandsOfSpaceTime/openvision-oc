// OpenVision OC - WithdrawnRequest.swift
// A recognizer can take back every word of a request it had heard (docs/fork/DECISIONS.md 125). This
// remembers them, so that a request that was really said doesn't end as nothing. Pure.

/// The last words of a request, for when the recognizer takes them all back.
public struct WithdrawnRequest: Sendable, Equatable {
    /// Fewer words than this aren't sent: a cough can be heard as "yeah".
    public static let minimumWords = 3

    private var words = ""
    private var times: [Duration] = []

    public init() {}

    /// The request as it is now.
    ///
    /// - Parameters:
    ///   - request: Empty when nothing of it is left.
    ///   - heard: The same words before the echo check left any out.
    ///   - times: When each word was heard, for the echo check; the last ones are `request`'s. Can be empty.
    public mutating func update(_ request: String, heard: String, heardAt times: [Duration] = []) {
        if SpokenRequest.hasWords(request) {
            words = request
            self.times = Array(times.suffix(WakePhraseMatcher.words(in: request).count))
        } else if SpokenRequest.hasWords(heard) {
            // The echo check took them: they were the reply's.
            self = WithdrawnRequest()
        }
    }

    /// What to send when nothing else was said. Nil for too few words, or when they were the reply's.
    public func request(isEcho: (_ words: String, _ times: [Duration]) -> Bool) -> String? {
        guard WakePhraseMatcher.words(in: words).count >= Self.minimumWords, !isEcho(words, times) else { return nil }
        return words
    }
}
