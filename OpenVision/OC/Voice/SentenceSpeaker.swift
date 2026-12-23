// OpenVision OC - SentenceSpeaker.swift
// Speaks a reply sentence by sentence with Apple's speech synthesis (docs/fork/PLAN.md section 7).
// Each sentence is rendered to buffers and played through Pocket mode's own engine, so that voice
// processing keeps it out of the microphone; the next one is rendered while one plays. When a
// sentence starts and when all is quiet come from the player, not from the synthesizer.

import AVFoundation
import OVCore

/// What PocketModeController needs from the voice.
@MainActor
protocol PocketSpeaker: AnyObject {
    /// A sentence can be heard now.
    var onStart: (@MainActor (String) -> Void)? { get set }
    /// Everything was heard, or `stop` cut it.
    var onIdle: (@MainActor () -> Void)? { get set }
    var isIdle: Bool { get }

    /// Picks the voice.
    func prepare()
    func speak(_ sentence: String)
    func stop()
    /// Says the sentences again that were lost with the engine.
    func restart()
}

/// Turns a sentence into sound.
@MainActor
protocol SpeechRenderer: AnyObject {
    /// `onBuffer` gets each buffer in order, then nil.
    func render(_ text: String, voice: String?, onBuffer: @escaping @MainActor (AVAudioPCMBuffer?) -> Void)
    func cancel()
}

@MainActor
final class SentenceSpeaker: PocketSpeaker {
    /// The first slice of a sentence: once it has played, the sentence has started.
    private static let firstSlice = 0.02
    /// With no buffer for this long, a sentence is given up.
    static let stallLimit = Duration.seconds(5)
    /// A sentence the engine loses this often is given up.
    static let lossLimit = 3

    var onStart: (@MainActor (String) -> Void)?
    var onIdle: (@MainActor () -> Void)?
    var isIdle: Bool { sentences.isEmpty }

    private struct Sentence {
        let id: Int
        let text: String
        var isRendered = false
        /// How often the engine was lost under it.
        var losses = 0
    }

    private let output: any SpeechOutput
    private let renderer: any SpeechRenderer
    private let clock: any Clock<Duration>
    private let pickVoice: @MainActor () -> String?
    private var voice: String?
    /// Not heard to the end yet, in order.
    private var sentences: [Sentence] = []
    private var lastId = 0
    private var rendering: Int?
    private var stall: Task<Void, Never>?

    init(
        output: any SpeechOutput,
        renderer: any SpeechRenderer,
        clock: any Clock<Duration> = ContinuousClock(),
        pickVoice: @escaping @MainActor () -> String?
    ) {
        self.output = output
        self.renderer = renderer
        self.clock = clock
        self.pickVoice = pickVoice
    }

    func prepare() {
        cancelRendering()
        sentences = []
        voice = pickVoice()
    }

    func speak(_ sentence: String) {
        add(sentence, losses: 0)
        renderNext()
    }

    private func add(_ text: String, losses: Int) {
        lastId += 1
        sentences.append(Sentence(id: lastId, text: text, losses: losses))
    }

    func stop() {
        let wasBusy = !isIdle
        cancelRendering()
        sentences = []
        output.stopSpeech()
        if wasBusy {
            onIdle?()
        }
    }

    func restart() {
        let lost = sentences
        guard !lost.isEmpty else { return }
        cancelRendering()
        sentences = []
        output.stopSpeech()
        for sentence in lost where sentence.losses < Self.lossLimit {
            add(sentence.text, losses: sentence.losses + 1)
        }
        if isIdle {
            onIdle?()
        } else {
            renderNext()
        }
    }

    private func cancelRendering() {
        stall?.cancel()
        if rendering != nil {
            rendering = nil
            renderer.cancel()
        }
    }

    private func renderNext() {
        guard rendering == nil, let next = sentences.first(where: { !$0.isRendered }) else { return }
        guard let format = output.speechFormat else {
            finish(next.id)
            return
        }
        rendering = next.id
        let converter = BufferConverter(to: format)
        var hasStarted = false
        watchForStall(next.id)
        renderer.render(next.text, voice: voice) { [weak self] buffer in
            guard let self, self.rendering == next.id else { return }
            self.watchForStall(next.id)
            guard let buffer else {
                self.rendered(next.id, last: converter.finish())
                return
            }
            guard let converted = converter.convert(buffer) else { return }
            if hasStarted {
                self.output.play(converted, whenDone: { _ in })
            } else {
                hasStarted = true
                self.playFirst(converted, of: next)
            }
        }
    }

    /// Plays a sentence's first buffer in two parts, to learn when the sentence can be heard.
    private func playFirst(_ buffer: AVAudioPCMBuffer, of sentence: Sentence) {
        let count = min(AVAudioFrameCount(buffer.format.sampleRate * Self.firstSlice), buffer.frameLength)
        guard let first = buffer.slice(from: 0, count: count) else { return }
        output.play(first) { [weak self] outcome in
            guard outcome == .played, let self, self.sentences.contains(where: { $0.id == sentence.id }) else { return }
            self.onStart?(sentence.text)
        }
        if let rest = buffer.slice(from: count, count: buffer.frameLength - count) {
            output.play(rest, whenDone: { _ in })
        }
    }

    private func rendered(_ id: Int, last: AVAudioPCMBuffer?) {
        stall?.cancel()
        rendering = nil
        if let index = sentences.firstIndex(where: { $0.id == id }) {
            sentences[index].isRendered = true
        }
        // A short silence ends every sentence: its end is the sentence's end, and a natural pause.
        let end = output.speechFormat.flatMap { AVAudioPCMBuffer.silence(0.12, format: $0) }
        if let last {
            output.play(last, whenDone: { _ in })
        }
        if let end {
            // When it was lost, `restart` says the sentence again.
            output.play(end) { [weak self] outcome in
                if outcome == .played { self?.finish(id) }
            }
        } else {
            finish(id)
        }
        renderNext()
    }

    private func finish(_ id: Int) {
        guard let index = sentences.firstIndex(where: { $0.id == id }) else { return }
        sentences.remove(at: index)
        if isIdle {
            onIdle?()
        } else {
            renderNext()
        }
    }

    private func watchForStall(_ id: Int) {
        stall?.cancel()
        stall = Task { [weak self, clock] in
            try? await clock.sleep(for: Self.stallLimit)
            guard !Task.isCancelled, let self, self.rendering == id else { return }
            OCLog.error(.voice, "The speech synthesizer stopped in the middle of a sentence")
            self.renderer.cancel()
            self.rendered(id, last: nil)
        }
    }
}

extension AVAudioPCMBuffer {
    /// Mono float frames `start ..< start + count`, or nil when there are none.
    func slice(from start: AVAudioFrameCount, count: AVAudioFrameCount) -> AVAudioPCMBuffer? {
        guard
            count > 0, start + count <= frameLength,
            let source = floatChannelData?[0],
            let part = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
            let target = part.floatChannelData?[0]
        else { return nil }
        target.update(from: source + Int(start), count: Int(count))
        part.frameLength = count
        return part
    }

    static func silence(_ seconds: Double, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let count = AVAudioFrameCount(seconds * format.sampleRate)
        guard
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
            let target = buffer.floatChannelData?[0]
        else { return nil }
        target.update(repeating: 0, count: Int(count))
        buffer.frameLength = count
        return buffer
    }
}

/// AVSpeechSynthesizer, rendering to buffers instead of playing by itself.
@MainActor
final class AppleSpeechRenderer: SpeechRenderer {
    private var synthesizer = AVSpeechSynthesizer()

    func render(_ text: String, voice: String?, onBuffer: @escaping @MainActor (AVAudioPCMBuffer?) -> Void) {
        let utterance = AVSpeechUtterance(string: text)
        if let voice {
            utterance.voice = AVSpeechSynthesisVoice(identifier: voice)
        }
        Self.write(utterance, with: synthesizer, onBuffer: onBuffer)
    }

    func cancel() {
        synthesizer.stopSpeaking(at: .immediate)
        // A cancelled write can leave a synthesizer that never answers again.
        synthesizer = AVSpeechSynthesizer()
    }

    /// Not on the main actor: the callback runs on the synthesizer's own thread. An empty buffer ends
    /// the sentence.
    private nonisolated static func write(
        _ utterance: AVSpeechUtterance,
        with synthesizer: AVSpeechSynthesizer,
        onBuffer: @escaping @MainActor (AVAudioPCMBuffer?) -> Void
    ) {
        synthesizer.write(utterance) { buffer in
            let sound = (buffer as? AVAudioPCMBuffer).flatMap { $0.frameLength > 0 ? $0 : nil }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { onBuffer(sound) }
            }
        }
    }

    /// The voice to speak with: `picked` if it's installed, else the best en-IN voice.
    static func bestVoice(picked: String?) -> AVSpeechSynthesisVoice? {
        let installed = AVSpeechSynthesisVoice.speechVoices()
        let voices = installed.map { voice in
            SpeechVoiceChoice.Voice(
                id: voice.identifier,
                language: voice.language,
                quality: voice.quality.rawValue,
                isNovelty: voice.voiceTraits.contains(.isNoveltyVoice) || voice.identifier.contains("eloquence")
                    || voice.identifier.hasPrefix("com.apple.speech.synthesis.voice")
            )
        }
        let best = SpeechVoiceChoice.best(of: voices, picked: picked)
        return installed.first { $0.identifier == best?.id }
    }
}
