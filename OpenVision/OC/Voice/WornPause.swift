// OpenVision OC - WornPause.swift
// What reaches the app while the glasses say "not worn" (docs/fork/DECISIONS.md 126). The wake phrase
// should end that pause when their sensor is wrong, but on 30 December 2026 it was never recognised, and
// the log couldn't tell a microphone that the glasses mute from a recognizer that heard nothing. Counts
// and a level only, never words.

import Accelerate
import AVFoundation
import Foundation

struct WornPause {
    /// Fed from the microphone all the time, and measures only during the pause.
    let meter = SoundMeter()
    /// Times Silero heard speech.
    var speech = 0
    /// Results from the recognizer, with or without words.
    var results = 0
    private var began: Duration?
    private var length: Duration?

    mutating func begin(at time: Duration) {
        speech = 0
        results = 0
        began = time
        length = nil
        meter.start()
    }

    mutating func end(at time: Duration) {
        guard let began, length == nil else { return }
        length = time - began
        meter.stop()
    }

    /// Nil before the first one.
    func summary(at time: Duration) -> String? {
        guard let began else { return nil }
        let seconds = Int((length ?? time - began) / .seconds(1))
        let sound = meter.loudest.map { "loudest sound \(Int($0.rounded())) dB" } ?? "no sound from the microphone"
        return "\(length == nil ? "This" : "Last") \"not worn\" pause: \(seconds) s, \(sound), "
            + "speech heard \(speech)x, recognizer results \(results)"
    }
}

/// The loudest sound the microphone gave.
final class SoundMeter: @unchecked Sendable {
    /// Digital silence, which a muted microphone gives.
    static let silence: Float = -120

    private let lock = NSLock()
    private var isOn = false
    private var peak: Float?

    /// In dB, where 0 is as loud as it goes. Nil when nothing came at all.
    var loudest: Float? {
        lock.withLock { peak }.map { max(Self.silence, 20 * log10(max($0, .leastNormalMagnitude))) }
    }

    func start() {
        lock.withLock {
            isOn = true
            peak = nil
        }
    }

    func stop() {
        lock.withLock { isOn = false }
    }

    /// On an audio thread.
    func hear(_ buffer: AVAudioPCMBuffer) {
        guard lock.withLock({ isOn }), buffer.frameLength > 0, let samples = buffer.floatChannelData?[0] else { return }
        let loudest = vDSP.maximumMagnitude(UnsafeBufferPointer(start: samples, count: Int(buffer.frameLength)))
        lock.withLock { peak = max(peak ?? 0, loudest) }
    }
}
