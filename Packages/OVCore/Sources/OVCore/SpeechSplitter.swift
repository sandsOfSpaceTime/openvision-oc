// OpenVision OC - SpeechSplitter.swift
// Splits a streamed reply into sentences for speech (docs/fork/PLAN.md sections 7 and 12;
// docs/fork/DECISIONS.md 46, 53 and 57). Fed the reply's whole text each time it changes, it
// hands each finished sentence to the speaker once, skips code blocks and URLs, and never speaks
// the gateway's abort notice. The boundary rule (a terminator followed by a break, or a newline)
// is upstream OpenVision's TextChunking (OpenVision/Views/VoiceAgent/VoiceAgentViewModel.swift),
// extended for abbreviations, list numbers and text still streaming.

import Foundation

/// One reply's speech: what has been handed to the speaker, and what comes next.
///
/// - `consumed` is the start of the reply already spoken or skipped. A text that doesn't start
///   with it adds nothing: the empty `replace` the gateway sends before every `final`, a shorter
///   retraction, or a reply rewritten after it began. The `final` continues from `consumed`.
/// - A terminator at the end of text still streaming is held until the next character shows
///   whether it ends a sentence, so "4." never splits "4.5 hours".
/// - Until something is spoken, text that is the abort notice, or could still become it, is held;
///   a reply that is the notice is never spoken.
public struct SpeechSplitter: Sendable {
    /// The start of the reply already spoken or skipped.
    public private(set) var consumed = ""
    /// True after the `final`: later updates add nothing.
    public private(set) var isFinished = false

    public init() {}

    /// Takes the reply's whole text so far and returns the sentences to speak now, in order.
    /// `isFinal` marks the `final` text, which flushes the last sentence.
    public mutating func update(_ text: String, isFinal: Bool) -> [String] {
        guard !isFinished else { return [] }
        if isFinal {
            isFinished = true
        }
        guard text.unicodeScalars.starts(with: consumed.unicodeScalars) else { return [] }
        if consumed.isEmpty, Self.mayBeAbortNotice(text, isFinal: isFinal) {
            return []
        }
        let rest = String(text.unicodeScalars.dropFirst(consumed.unicodeScalars.count))
        let atLineStart = consumed.isEmpty || consumed.last?.isNewline == true
        let (sentences, end) = Self.split(rest, atLineStart: atLineStart, isFinal: isFinal)
        consumed += rest[..<end]
        return sentences
    }

    // MARK: The abort notice

    /// True when `text` is the abort notice, or, while it streams, could still become it.
    static func mayBeAbortNotice(_ text: String, isFinal: Bool) -> Bool {
        let lead = String(text.unicodeScalars.drop(while: StopCommand.isJSWhitespace))
        let notice = StopCommand.abortNotice.unicodeScalars
        if lead.unicodeScalars.starts(with: notice) {
            return true
        }
        return !isFinal && !lead.isEmpty && notice.starts(with: lead.unicodeScalars)
    }

    // MARK: Splitting

    static let terminators: Set<Character> = [".", "!", "?", "\u{2026}", "\u{3002}", "\u{FF01}", "\u{FF1F}"]
    /// Kept with the sentence they close: `He said "stop." Then…`
    static let closers: Set<Character> = ["\"", "'", "\u{201D}", "\u{2019}", ")", "]", "}", "\u{00BB}"]
    /// Full-width terminators end a sentence with no space after them, as in Chinese and Japanese.
    static let wideTerminators: Set<Character> = ["\u{3002}", "\u{FF01}", "\u{FF1F}"]
    /// Words whose period never ends a sentence.
    static let abbreviations: Set<String> = [
        "e.g", "i.e", "dr", "mr", "mrs", "ms", "prof", "st", "vs", "rs", "approx", "cf", "jr", "sr", "mt"
    ]
    /// Words whose period ends a sentence only before a capital letter.
    static let ambiguousAbbreviations: Set<String> = ["etc", "a.m", "p.m"]

    private enum Decision {
        case boundary
        case notBoundary
        /// The character that decides hasn't arrived yet.
        case undecided
    }

    /// Splits `text`, which follows what is consumed, into finished sentences. Returns them, and
    /// where the unfinished part starts: everything before it is consumed.
    static func split(_ text: String, atLineStart: Bool, isFinal: Bool) -> ([String], String.Index) {
        var scan = Scan(text: text, isFinal: isFinal, lineStart: atLineStart)
        scan.run()
        return (scan.sentences, scan.start)
    }

    /// One pass over the text after `consumed`.
    private struct Scan {
        let text: String
        let isFinal: Bool
        var lineStart: Bool
        var sentences: [String] = []
        /// Where the sentence being read starts: everything before it is done.
        var start: String.Index
        var index: String.Index

        init(text: String, isFinal: Bool, lineStart: Bool) {
            self.text = text
            self.isFinal = isFinal
            self.lineStart = lineStart
            start = text.startIndex
            index = text.startIndex
        }

        /// Reads to the end, or stops where the text must grow before it can be split.
        mutating func run() {
            while index < text.endIndex {
                if lineStart {
                    lineStart = false
                    guard skipCodeBlock() else { return }
                    if lineStart {
                        continue
                    }
                }
                let character = text[index]
                if character.isNewline {
                    index = text.index(after: index)
                    emit(upTo: index)
                    lineStart = true
                } else if terminators.contains(character) {
                    guard readTerminator(character) else { return }
                } else {
                    index = text.index(after: index)
                }
            }
            if isFinal {
                emit(upTo: text.endIndex)
            }
        }

        /// At a line's start, skips a code block that opens there. False while the block is still
        /// open: the final text's open block is skipped to its end, and streaming text waits.
        private mutating func skipCodeBlock() -> Bool {
            let content = text[index...].drop { $0 == " " || $0 == "\t" }
            guard let fence = fence(at: content) else { return true }
            emit(upTo: index)
            guard let after = endOfCodeBlock(in: text, from: content.startIndex, fence: fence) else {
                if isFinal {
                    start = text.endIndex
                }
                return false
            }
            start = after
            index = after
            lineStart = true
            return true
        }

        /// Reads a run of terminators and closers, and ends the sentence after it if it should.
        /// False when the text must grow before that can be decided.
        private mutating func readTerminator(_ character: Character) -> Bool {
            var after = text.index(after: index)
            while after < text.endIndex, terminators.contains(text[after]) || closers.contains(text[after]) {
                after = text.index(after: after)
            }
            guard after < text.endIndex else {
                index = after
                return isFinal
            }
            if text[after].isWhitespace || wideTerminators.contains(character) {
                switch decide(text, sentenceStart: start, terminator: index, after: after) {
                case .boundary:
                    emit(upTo: after)
                case .notBoundary:
                    break
                case .undecided:
                    guard isFinal else { return false }
                    emit(upTo: after)
                }
            }
            index = after
            return true
        }

        private mutating func emit(upTo end: String.Index) {
            if let sentence = speakable(text[start..<end]) {
                sentences.append(sentence)
            }
            start = end
        }
    }

    /// Whether the terminator at `terminator`, followed by whitespace at `after`, ends a sentence.
    private static func decide(
        _ text: String,
        sentenceStart: String.Index,
        terminator: String.Index,
        after: String.Index
    ) -> Decision {
        guard text[terminator] == "." else { return .boundary }
        // The word before the period, with any periods inside it: "e.g", "a.m", "Dr", "700".
        var wordStart = terminator
        while wordStart > sentenceStart {
            let previous = text.index(before: wordStart)
            let character = text[previous]
            guard character.isLetter || character.isNumber || character == "." else { break }
            wordStart = previous
        }
        let word = text[wordStart..<terminator].lowercased()
        guard !word.isEmpty else { return .boundary }
        // A list number, such as "1." at the start of a line.
        if word.allSatisfy(\.isNumber), text[sentenceStart..<wordStart].allSatisfy(\.isWhitespace) {
            return .notBoundary
        }
        if abbreviations.contains(word) {
            return .notBoundary
        }
        // An initial, such as the "J." in "J. K. Rowling".
        if word.count == 1, text[wordStart].isUppercase {
            return .notBoundary
        }
        if ambiguousAbbreviations.contains(word) {
            guard let next = text[after...].first(where: { !$0.isWhitespace || $0.isNewline }) else {
                return .undecided
            }
            return next.isNewline || next.isUppercase ? .boundary : .notBoundary
        }
        return .boundary
    }

    // MARK: Code blocks

    /// The fence that opens a code block at the start of `line`: three backticks or tildes.
    private static func fence(at line: Substring) -> Character? {
        if line.hasPrefix("```") {
            return "`"
        }
        return line.hasPrefix("~~~") ? "~" : nil
    }

    /// Where the text after a code block's closing fence starts, or nil while the block is open.
    private static func endOfCodeBlock(in text: String, from open: String.Index, fence: Character) -> String.Index? {
        guard var lineEnd = text[open...].firstIndex(where: \.isNewline) else { return nil }
        while lineEnd < text.endIndex {
            let lineStart = text.index(after: lineEnd)
            let content = text[lineStart...].drop { $0 == " " || $0 == "\t" }
            let next = text[lineStart...].firstIndex(where: \.isNewline)
            if content.hasPrefix(String(repeating: fence, count: 3)) {
                return next.map { text.index(after: $0) } ?? text.endIndex
            }
            guard let next else { return nil }
            lineEnd = next
        }
        return nil
    }

    // MARK: Cleaning

    /// The sentence as it should be spoken, or nil when nothing in it can be: markdown links read
    /// as their text, URLs removed, and list, heading, quote and emphasis marks dropped.
    static func speakable(_ raw: Substring) -> String? {
        var text = String(raw)
        text = TextPattern.replacing(#"!\[[^\]\n]*\]\([^)\n]*\)"#, in: text, with: "")
        text = TextPattern.replacing(#"\[([^\]\n]*)\]\([^)\n]*\)"#, in: text, with: "$1")
        text = TextPattern.replacing(#"<?(?:https?://|www\.)[^\s<>]*[^\s<>.,;:!?'")\]]>?"#, in: text, with: "")
        let lineMarks = #"^[ \t]*(?:#{1,6}[ \t]+|>[ \t]*|[-*+\x{2022}][ \t]+)"#
        text = TextPattern.replacing(lineMarks, in: text, with: "", multiline: true)
        text = tableRow(text) ?? text
        text = TextPattern.replacing(#"</?[A-Za-z][^<>\n]*>"#, in: text, with: " ")
        // Emphasis with underscores, but not the ones inside a name such as due_date.
        text = TextPattern.replacing(#"(?<![\p{L}\p{N}_])_([^_\n]+)_(?![\p{L}\p{N}_])"#, in: text, with: "$1")
        text = TextPattern.replacing(#"\*\*|__|~~|[*`]"#, in: text, with: "")
        text = TextPattern.replacing(#"\s+"#, in: text, with: " ")
        text = TextPattern.replacing(#" +([.,;:!?\x{2026}])"#, in: text, with: "$1")
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
        return text
    }

    /// A table row, "| Task | Due |", as "Task, Due"; the line under its heading as nothing. Nil when
    /// `line` isn't a row.
    private static func tableRow(_ line: String) -> String? {
        let row = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard row.count > 1, row.hasPrefix("|"), row.hasSuffix("|") else { return nil }
        let cells = row.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        return cells.filter { !$0.isEmpty }.joined(separator: ", ")
    }
}
