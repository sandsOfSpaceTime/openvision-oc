// OpenVision OC - UtteranceTranscript.swift
// What the on-device recognizer has heard since the last utterance ended (docs/fork/PLAN.md section
// 7). Recognizers report phrases with their place in the audio: each is revised until it's final, and
// one can still be revised, or finished, after the app has moved on to the next utterance.
// SFSpeechRecognizer adds two habits (docs/fork/DECISIONS.md 114): its tasks overlap, because the old
// one's final comes after the new one has started, and a task's text can start over after a pause.
// Pure: the audio's time comes in with each phrase.

/// Joins the recognizer's phrases into one utterance, and starts a new one on request.
///
/// Each task's words are kept apart, so a late phrase of one never touches another's. `startNew` cuts
/// the audio there. A phrase that ended before the cut is dropped, so "Hey Jarvis, what time is it?"
/// can't wake again when its final comes after it was sent; one that crosses the cut loses the words
/// already heard.
public struct UtteranceTranscript: Sendable, Equatable {
    /// One phrase, or a revision of the last one.
    public struct Piece: Sendable, Equatable {
        public let text: String
        /// Where it is in the audio fed to the recognizer.
        public let start: Duration
        public let end: Duration
        /// False while the recognizer may still revise it.
        public let isFinal: Bool
        /// The recognition task it comes from. Later tasks have higher numbers.
        public let task: Int
        /// The task's text can start over after a pause, without the words before it.
        public let canStartOver: Bool

        public init(
            text: String, start: Duration, end: Duration, isFinal: Bool, task: Int = 0, canStartOver: Bool = false
        ) {
            self.text = text
            self.start = start
            self.end = end
            self.isFinal = isFinal
            self.task = task
            self.canStartOver = canStartOver
        }

        public var wordCount: Int { WakePhraseMatcher.words(in: text).count }
    }

    /// Text that has no words in common with what it replaces, this long after it, has started over.
    static let startOverPause = Duration.seconds(1)

    /// What one task has said in this utterance.
    fileprivate struct Spoken: Sendable, Equatable {
        let task: Int
        /// Finished phrases, and text from before the task started over.
        var done: [String] = []
        /// How many of `done` belong to the phrase that is still open.
        var startedOver = 0
        /// The open phrase, without the words from before the cut.
        var open = ""
        /// The open phrase as the recognizer gave it, and when it last changed.
        var raw = ""
        var changed = Duration.zero
        /// Words of the open phrase from before the cut.
        var staleWords = 0

        var isOpen: Bool { !open.isEmpty }
    }

    private var tasks: [Spoken] = []
    private var cut = Duration.zero
    /// Earlier tasks belong to utterances that ended.
    private var firstTask = Int.min

    public init() {}

    /// The utterance so far.
    public var text: String {
        tasks.flatMap { $0.done + [$0.open] }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// True when nothing in `text` can still be revised.
    public var isSettled: Bool {
        !tasks.contains(where: \.isOpen)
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
        guard piece.task >= firstTask else { return false }
        let before = text
        let index = tasks.firstIndex { $0.task == piece.task } ?? insert(piece.task)
        if piece.end <= cut {
            tasks[index].isBeforeTheCut(piece)
        } else {
            tasks[index].take(piece, startsBeforeCut: piece.start < cut)
        }
        return text != before
    }

    private mutating func insert(_ task: Int) -> Int {
        let index = tasks.firstIndex { $0.task > task } ?? tasks.endIndex
        tasks.insert(Spoken(task: task), at: index)
        return index
    }

    /// Ends the utterance at `time`, how much audio has been fed so far. With `task`, the recognizer
    /// started that task there, and nothing an earlier one says counts any more.
    public mutating func startNew(at time: Duration, task: Int? = nil) {
        if let task { firstTask = max(firstTask, task) }
        tasks = tasks.filter { $0.task >= firstTask }.map { old in
            // Only what can still be revised matters from here on.
            var new = Spoken(task: old.task)
            new.staleWords = old.staleWords + WakePhraseMatcher.words(in: old.open).count
            new.raw = old.raw
            new.changed = old.changed
            return new
        }
        cut = max(cut, time)
    }

    fileprivate static func dropWords(_ count: Int, from text: String) -> String {
        guard count > 0 else { return text }
        let words = WakePhraseMatcher.words(in: text)
        guard count < words.count else { return "" }
        return String(text[words[count].range.lowerBound...])
    }
}

extension UtteranceTranscript.Spoken {
    /// A late phrase, or revision, of an utterance that ended.
    fileprivate mutating func isBeforeTheCut(_ piece: UtteranceTranscript.Piece) {
        open = ""
        if piece.isFinal {
            closePhrase()
        } else if SpokenRequest.hasWords(piece.text) {
            // How many of its words to drop when it goes on.
            staleWords = WakePhraseMatcher.words(in: piece.text).count
            raw = piece.text
            changed = piece.end
        }
    }

    fileprivate mutating func take(_ piece: UtteranceTranscript.Piece, startsBeforeCut: Bool) {
        let heard = piece.text.trimmingEdges()
        // No words, or only punctuation: the ones already heard stay.
        if SpokenRequest.hasWords(heard) {
            if hasStartedOver(piece) {
                if !open.isEmpty {
                    done.append(open)
                    startedOver += 1
                }
                staleWords = 0
            } else if startedOver > 0, let first = done.suffix(startedOver).first, Self.agree(first, heard) {
                // The whole phrase again, with what came before it started over.
                done.removeLast(startedOver)
                startedOver = 0
            }
            open = (startsBeforeCut ? UtteranceTranscript.dropWords(staleWords, from: heard) : heard).trimmingEdges()
            if raw != heard { changed = piece.end }
            raw = heard
        }
        if piece.isFinal { closePhrase() }
    }

    private mutating func closePhrase() {
        if !open.isEmpty { done.append(open) }
        open = ""
        raw = ""
        staleWords = 0
        startedOver = 0
    }

    private func hasStartedOver(_ piece: UtteranceTranscript.Piece) -> Bool {
        piece.canStartOver && !raw.isEmpty
            && piece.end - changed >= UtteranceTranscript.startOverPause
            && !Self.agree(raw, piece.text)
    }

    /// Whether two texts are versions of the same phrase: they begin with the same two words, or most of
    /// their words agree. A text much shorter than the one before has started over.
    private static func agree(_ old: String, _ new: String) -> Bool {
        let old = WakePhraseMatcher.words(in: old).map(\.normalized)
        let new = WakePhraseMatcher.words(in: new).map(\.normalized)
        guard new.count * 2 > old.count else { return false }
        if new.count > 1, old.prefix(2) == new.prefix(2) { return true }
        let same = zip(old, new).filter { $0 == $1 }.count
        return same * 2 > min(old.count, new.count)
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
