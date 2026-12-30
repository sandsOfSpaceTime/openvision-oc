// OpenVision OC - PocketModeController+Diagnostics.swift
// What Pocket mode shows in Diagnostics and its export, and how it names its states there and in the log:
// states, counts, levels and times, never words or names.

import Foundation
import OVCore

extension PocketMode.State {
    /// Whether what is heard matters.
    var isListening: Bool {
        switch self {
        case .off, .paused: return false
        case .armed, .capturing, .thinking, .speaking, .followUp: return true
        }
    }

    var isThinking: Bool {
        if case .thinking = self { return true }
        return false
    }

    /// Paused because the glasses say "not worn", alone or with an interruption.
    var isWithoutGlasses: Bool {
        if case .paused(let reasons) = self { return reasons.contains(.glassesOff) }
        return false
    }

    /// Without the request.
    var logName: String {
        switch self {
        case .off: return "off"
        case .armed: return "armed"
        case .capturing: return "capturing"
        case .thinking(let unsent): return unsent == nil ? "thinking" : "waiting for the connection"
        case .speaking: return "speaking"
        case .followUp: return "follow-up"
        case .paused: return "paused"
        }
    }
}

// MARK: - Diagnostics

extension PocketModeController {
    var diagnosticLines: [String] {
        let voiceProcessing = environment.audio.isVoiceProcessingOn ? "on" : "off"
        let silero = environment.audio.detectsSpeech ? "loaded" : "not loaded"
        var lines = [
            "Pocket mode: \(state.logName)",
            "Recognizer: \(recognizerName ?? "not running")"
        ]
        if state != .off {
            lines.append("Voice processing \(voiceProcessing), Silero \(silero)")
            lines.append("Other apps' audio: \(environment.audio.otherAudio ?? "not lowered")")
        }
        if let lastSiri { lines.append("Siri's last command: \(lastSiri)") }
        if let lastStop { lines.append("Listening last stopped: \(lastStop)") }
        if let whileOff = whileOff.summary(at: now) { lines.append(whileOff) }
        if let messages = briefings.summary { lines.append(messages) }
        lines.append("Since Pocket mode started: \(wakes) wakes, \(misses) near misses, \(bargeIns) interruptions")
        return lines + timings.lines + photos.map { "Photo: \($0.summary)" } + trace.lines
    }
}

/// The recognizer's last results, without their words: if the wake phrase stops working, this shows what
/// came instead (docs/fork/DECISIONS.md 114).
struct RecognizerTrace {
    private static let limit = 40
    private static let perLine = 8
    private var results: [String] = []

    /// Such as "t3 4w final (armed)": task 3, four words. A result can be only a full stop.
    mutating func add(_ piece: UtteranceTranscript.Piece, state: String) {
        let isPunctuation = piece.wordCount == 0 && piece.text.contains { !$0.isWhitespace }
        let words = isPunctuation ? "punctuation" : "\(piece.wordCount)w"
        results.append("t\(piece.task) \(words)\(piece.isFinal ? " final" : "") (\(state))")
        if results.count > Self.limit { results.removeFirst() }
    }

    var lines: [String] {
        stride(from: 0, to: results.count, by: Self.perLine).map { start in
            (start == 0 ? "Last recognizer results: " : "") + results[start..<min(start + Self.perLine, results.count)]
                .joined(separator: ", ")
        }
    }
}
