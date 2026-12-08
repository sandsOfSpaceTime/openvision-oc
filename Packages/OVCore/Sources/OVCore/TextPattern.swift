// OpenVision OC - TextPattern.swift
// Regular-expression replacement for the voice text helpers (StopCommand, SpeechSplitter), through
// Foundation's NSRegularExpression, which runs the same on Linux and iOS.

import Foundation

enum TextPattern {
    /// Replaces every match of `pattern` with `template` (`$1` for a group). `multiline` makes `^`
    /// match at each line's start, as JavaScript's `m` flag does. The patterns are constants, so
    /// one that fails to compile is a bug the tests catch; the text then comes back unchanged.
    static func replacing(
        _ pattern: String,
        in text: String,
        with template: String,
        multiline: Bool = false
    ) -> String {
        let options: NSRegularExpression.Options = multiline ? [.anchorsMatchLines] : []
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return text }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }
}
