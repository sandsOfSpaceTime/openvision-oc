// OpenVision OC - AudioBuffers.swift
// Two small conversions for Pocket mode's audio (docs/fork/PLAN.md section 7): the first channel of
// the microphone, since with voice processing on the input can report several (5 on some iPhones),
// and resampling, for the recognizer's format and for the player's.

import AVFoundation

enum MonoBuffer {
    /// `buffer`'s first channel, or `buffer` itself when it has only one. Nil for a format that isn't
    /// float or integer PCM.
    static func firstChannel(of buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard buffer.format.channelCount > 1 else { return buffer }
        guard
            let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: buffer.format.sampleRate, channels: 1, interleaved: false
            ),
            let mono = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: max(buffer.frameLength, 1)),
            let target = mono.floatChannelData?[0]
        else { return nil }
        let frames = Int(buffer.frameLength)
        // 1 when each channel has its own memory, the channel count when they're interleaved.
        let stride = buffer.stride
        if let source = buffer.floatChannelData?[0] {
            for frame in 0..<frames {
                target[frame] = source[frame * stride]
            }
        } else if let source = buffer.int16ChannelData?[0] {
            for frame in 0..<frames {
                target[frame] = Float(source[frame * stride]) / 32_768
            }
        } else if let source = buffer.int32ChannelData?[0] {
            for frame in 0..<frames {
                target[frame] = Float(source[frame * stride]) / 2_147_483_648
            }
        } else {
            return nil
        }
        mono.frameLength = buffer.frameLength
        return mono
    }
}

/// Converts a stream of buffers to one format, keeping the resampler's state between them. Used from
/// one thread at a time.
final class BufferConverter: @unchecked Sendable {
    let format: AVAudioFormat
    private var converter: AVAudioConverter?

    init(to format: AVAudioFormat) {
        self.format = format
    }

    /// Nil when nothing came out, or the buffer can't be converted.
    func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if buffer.format == format {
            return buffer
        }
        if converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: format)
        }
        return run(frames: buffer.frameLength, rate: buffer.format.sampleRate, input: buffer)
    }

    /// The last samples, held back by the resampler.
    func finish() -> AVAudioPCMBuffer? {
        guard let converter else { return nil }
        defer { self.converter = nil }
        return run(frames: 1_024, rate: converter.inputFormat.sampleRate, input: nil)
    }

    private func run(frames: AVAudioFrameCount, rate: Double, input: AVAudioPCMBuffer?) -> AVAudioPCMBuffer? {
        guard let converter, rate > 0 else { return nil }
        let capacity = AVAudioFrameCount(Double(frames) * format.sampleRate / rate) + 1_024
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var pending = input
        var problem: NSError?
        converter.convert(to: output, error: &problem) { _, status in
            guard let next = pending else {
                status.pointee = input == nil ? .endOfStream : .noDataNow
                return nil
            }
            pending = nil
            status.pointee = .haveData
            return next
        }
        return problem == nil && output.frameLength > 0 ? output : nil
    }
}
