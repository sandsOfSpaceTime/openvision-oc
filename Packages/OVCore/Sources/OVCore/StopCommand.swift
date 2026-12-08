// OpenVision OC - StopCommand.swift
// Stop commands (docs/fork/PLAN.md section 7; docs/fork/DECISIONS.md 51, 53 and 54): a request that
// is only a stop word, such as "stop" or "please stop", aborts the active run with chat.abort and is
// never sent. Ported from OpenClaw 2026.11.3 (MIT; see THIRD_PARTY_NOTICES.md): the words and their
// normalisation from src/auto-reply/reply/abort-trigger-text.ts, the "/stop" check from
// abort-primitives.ts, the prefix stripping from mentions.ts (stripStructuralPrefixes) and history.ts,
// and the abort notice from abort.ts (formatAbortReplyText).

import Foundation

/// OpenClaw's stop words, and what the gateway says when a turn is one.
///
/// The gateway catches a stop word on two paths. `chat.send` checks the message as it is: a bare
/// "stop" aborts the session's runs and answers like `chat.abort`, with no notice. Reply dispatch
/// checks it again after stripping `[…]` envelopes and "Name: " prefixes, so "Jarvis: stop" is
/// admitted as a turn, stops the runs and ends with `abortNotice`. `isStopCommand` is true on
/// either path, so the app calls `chat.abort` instead of sending it.
public enum StopCommand {
    /// `ABORT_TRIGGERS`, verbatim: compared with `normalize(_:)`'s result.
    public static let words: Set<String> = [
        "stop",
        "esc",
        "abort",
        "exit",
        "interrupt",
        "detente",
        "deten",
        "detén",
        "arrete",
        "arrête",
        "停止",
        "停下来",
        "暂停",
        "やめて",
        "止めて",
        "रुको",
        "توقف",
        "стоп",
        "остановись",
        "останови",
        "остановить",
        "прекрати",
        "halt",
        "anhalten",
        "aufhören",
        "hoer auf",
        "stopp",
        "pare",
        "stop openclaw",
        "openclaw stop",
        "stop action",
        "stop current action",
        "stop run",
        "stop current run",
        "stop agent",
        "stop the agent",
        "stop don't do anything",
        "stop dont do anything",
        "stop do not do anything",
        "stop doing anything",
        "do not do that",
        "please stop",
        "stop please"
    ]

    /// The `final` text that ends a turn the gateway's reply dispatch took as a stop word. The
    /// gateway may add " Stopped 2 sub-agents." or a note that cancellation was incomplete.
    public static let abortNotice = "\u{2699}\u{FE0F} Agent was aborted."

    /// True when a request is only a stop word, on either of the gateway's paths.
    public static func isStopCommand(_ request: String) -> Bool {
        isAbortRequestText(request) || isAbortRequestText(stripStructuralPrefixes(request))
    }

    /// True when a reply's text is the gateway's abort notice, with or without its suffixes.
    public static func isAbortNotice(_ text: String) -> Bool {
        trimJS(text).hasPrefix(abortNotice)
    }

    /// `normalizeAbortTriggerText`: trimmed and lowercased; curly apostrophes and backticks become
    /// straight ones; whitespace runs become one space; a trailing run of punctuation goes.
    public static func normalize(_ text: String) -> String {
        let lowered = trimJS(text).lowercased()
        var scalars = String.UnicodeScalarView()
        var inSpace = false
        for scalar in lowered.unicodeScalars {
            if isJSWhitespace(scalar) {
                if !inSpace {
                    scalars.append(" ")
                }
                inSpace = true
                continue
            }
            inSpace = false
            scalars.append(scalar == "\u{2019}" || scalar == "`" ? "'" : scalar)
        }
        while let last = scalars.last, trailingPunctuation.contains(last) {
            scalars.removeLast()
        }
        return trimJS(String(scalars))
    }

    // MARK: Ported internals

    /// `isAbortRequestText`. `normalizeCommandBody` only trims text that isn't a slash command;
    /// slash aliases aren't ported, because speech never produces them.
    static func isAbortRequestText(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        let normalized = normalize(text)
        return normalized == "/stop" || words.contains(normalized)
    }

    /// `stripStructuralPrefixes`: drops leading `[…]` envelopes and a "Name: " sender prefix at
    /// the start of each line, as reply dispatch does before it looks for a stop word.
    static func stripStructuralPrefixes(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        let trimmedStart = String(text.unicodeScalars.drop(while: isJSWhitespace))
        if historyContextMarkers.contains(where: { trimmedStart.hasPrefix($0) }) {
            return trimJS(text)
        }
        let afterEnvelope = TextPattern.replacing(#"^(?:[ \t]*\[[^\]\n]+\][ \t]*)+"#, in: text, with: "")
        let senderPrefix = afterEnvelope == text
            ? #"^[ \t]*(?!/)[^\n:]{1,120}:\#(jsSpace)+"#
            : #"^[ \t]*[^\n:]{1,120}:\#(jsSpace)+"#
        let withoutSenders = TextPattern.replacing(senderPrefix, in: afterEnvelope, with: "", multiline: true)
        // A literal backslash and n, as some channels send a line break.
        let stripped = trimJS(withoutSenders.replacingOccurrences(of: #"\n"#, with: " "))
        let spaces = stripped.hasPrefix("/") ? #"[ \t]+"# : "\(jsSpace)+"
        return TextPattern.replacing(spaces, in: stripped, with: " ")
    }

    /// The gateway's markers for a batch of earlier messages: such text is never a command.
    static let historyContextMarkers = [
        "[Chat messages since your last reply - for context]",
        "[Recent chat messages - for context]"
    ]

    /// `ABORT_PUNCTUATION`, after `’` has become `'`.
    static let trailingPunctuation: Set<Unicode.Scalar> = [
        ".", "!", "?", "\u{FF01}", "\u{FF1F}", "\u{2026}", ",", "\u{FF0C}", "\u{3002}", ";", "\u{FF1B}",
        ":", "\u{FF1A}", "'", "\"", "\u{2019}", "\u{201D}", ")", "]", "}"
    ]

    /// JavaScript's `\s`, as a regular-expression class.
    static let jsSpace = #"[\t\n\x{0B}\f\r \x{A0}\x{1680}\x{2000}-\x{200A}"#
        + #"\x{2028}\x{2029}\x{202F}\x{205F}\x{3000}\x{FEFF}]"#

    /// The characters JavaScript's `\s` and `trim()` treat as whitespace.
    static func isJSWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF:
            true
        default:
            false
        }
    }

    /// JavaScript's `trim()`.
    static func trimJS(_ text: String) -> String {
        var scalars = Substring(text).unicodeScalars
        while let first = scalars.first, isJSWhitespace(first) {
            scalars.removeFirst()
        }
        while let last = scalars.last, isJSWhitespace(last) {
            scalars.removeLast()
        }
        return String(scalars)
    }
}
