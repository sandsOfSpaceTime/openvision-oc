// OpenVision OC - Earcons.swift
// Pocket mode's sounds (docs/fork/PLAN.md section 7), so you know its state without looking. Short
// tones made in code, inside the glasses' phone-call band (300 to 3,400 Hz).

import AVFoundation
import OVCore

enum Earcon: CaseIterable {
    case armed, capturing, sent, stillWorking, error, stopped, pairingNeeded, briefing

    /// Nil for the cue that is spoken instead.
    init?(_ cue: PocketMode.Cue) {
        switch cue {
        case .armed: self = .armed
        case .capturing: self = .capturing
        case .sent: self = .sent
        case .stillWorking: self = .stillWorking
        case .error: self = .error
        case .stopped: self = .stopped
        case .briefing: self = .briefing
        case .listeningAgain: return nil
        }
    }

    private struct Tone {
        let frequency: Double
        let seconds: Double
    }

    /// Rising means ready, falling means over; 0 Hz is a gap.
    private var tones: [Tone] {
        switch self {
        case .armed: return [Tone(frequency: 660, seconds: 0.09), Tone(frequency: 990, seconds: 0.12)]
        case .capturing: return [Tone(frequency: 1_320, seconds: 0.08)]
        case .sent: return [Tone(frequency: 880, seconds: 0.05), Tone(frequency: 1_175, seconds: 0.05)]
        case .stillWorking:
            return [Tone(frequency: 590, seconds: 0.07), Tone(frequency: 0, seconds: 0.08),
                    Tone(frequency: 590, seconds: 0.07)]
        case .error: return [Tone(frequency: 440, seconds: 0.14), Tone(frequency: 330, seconds: 0.2)]
        case .stopped:
            return [Tone(frequency: 880, seconds: 0.1), Tone(frequency: 660, seconds: 0.1),
                    Tone(frequency: 440, seconds: 0.16)]
        case .pairingNeeded:
            return [Tone(frequency: 520, seconds: 0.1), Tone(frequency: 0, seconds: 0.06),
                    Tone(frequency: 520, seconds: 0.1), Tone(frequency: 0, seconds: 0.06),
                    Tone(frequency: 780, seconds: 0.18)]
        case .briefing:
            return [Tone(frequency: 1_047, seconds: 0.1), Tone(frequency: 784, seconds: 0.1),
                    Tone(frequency: 1_047, seconds: 0.16)]
        }
    }

    /// Mono samples between -1 and 1. Each tone fades in and out, so it doesn't click.
    func samples(rate: Double) -> [Float] {
        let fade = 0.008
        return tones.flatMap { tone -> [Float] in
            (0..<Int(tone.seconds * rate)).map { index in
                guard tone.frequency > 0 else { return 0 }
                let time = Double(index) / rate
                let level = min(1, time / fade, (tone.seconds - time) / fade)
                return Float(0.28 * level * sin(2 * .pi * tone.frequency * time))
            }
        }
    }

    func buffer(format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let samples = samples(rate: format.sampleRate)
        guard
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
            let target = buffer.floatChannelData?[0]
        else { return nil }
        for (index, sample) in samples.enumerated() {
            target[index] = sample
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        return buffer
    }

    /// A 16-bit WAV file, for when the engine isn't running.
    func wav(rate: Int = 24_000) -> Data {
        let samples = samples(rate: Double(rate)).map { Int16($0 * 32_767) }
        let byteCount = samples.count * 2
        var data = Data()
        func add<Value: FixedWidthInteger>(_ value: Value) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: Array("RIFF".utf8))
        add(UInt32(36 + byteCount))
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        add(UInt32(16))
        add(UInt16(1))
        add(UInt16(1))
        add(UInt32(rate))
        add(UInt32(rate * 2))
        add(UInt16(2))
        add(UInt16(16))
        data.append(contentsOf: Array("data".utf8))
        add(UInt32(byteCount))
        samples.forEach { add($0) }
        return data
    }
}
