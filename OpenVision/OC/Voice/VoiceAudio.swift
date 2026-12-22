// OpenVision OC - VoiceAudio.swift
// Pocket mode's microphone and speaker (docs/fork/PLAN.md section 7): upstream's playAndRecord and
// voiceChat session with the glasses as input whenever they're connected, and one AVAudioEngine with
// voice processing. Everything the app says plays through that same engine, because voice processing
// removes what its own engine plays from the microphone. The microphone's first channel goes to the
// recognizer and to Silero (upstream's SpeechActivityDetector). The engine is built again after a
// route change, as upstream learned to do.

import AVFoundation
import Foundation

/// What PocketModeController needs from the microphone and the speaker.
@MainActor
protocol PocketAudio: AnyObject {
    /// True when iOS removes the app's own sound from the microphone.
    var isVoiceProcessingOn: Bool { get }
    /// The microphone in use, by name: for the screen only.
    var inputName: String { get }
    /// True once Silero is loaded and says when you speak.
    var detectsSpeech: Bool { get }
    var events: PocketAudioEvents { get set }

    /// `feed` gets the microphone's first channel, off the main thread.
    func start(feed: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws
    func pause()
    func resume() throws
    func stop()
    func play(_ earcon: Earcon)
}

struct PocketAudioEvents {
    var speechStarted: @MainActor () -> Void = {}
    var speechEnded: @MainActor () -> Void = {}
    var inputChanged: @MainActor () -> Void = {}
    /// The engine was built again: what was playing is gone.
    var playbackLost: @MainActor () -> Void = {}
    var interruptionBegan: @MainActor () -> Void = {}
    var interruptionEnded: @MainActor () -> Void = {}
    /// The microphone couldn't be started again.
    var failed: @MainActor () -> Void = {}
}

/// Where SentenceSpeaker plays.
@MainActor
protocol SpeechOutput: AnyObject {
    var speechFormat: AVAudioFormat? { get }
    /// `whenPlayed` runs once the buffer has been heard, or was dropped by `stopSpeech`. False when
    /// nothing can play now.
    func play(_ buffer: AVAudioPCMBuffer, whenPlayed: @escaping @MainActor () -> Void) -> Bool
    func stopSpeech()
}

enum VoiceAudioError: LocalizedError {
    case noMicrophone

    var errorDescription: String? {
        "The microphone isn't available. A call or another app may be using it."
    }
}

@MainActor
final class VoiceAudio: PocketAudio, SpeechOutput {
    /// Silence Silero waits for before it says speech ended: one of its 256 ms steps.
    nonisolated static let minSilence = 0.25
    private static let restartLimit = 4

    var events = PocketAudioEvents()
    private(set) var isVoiceProcessingOn = false
    private(set) var inputName = ""
    let speechFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false
    )

    private struct Running {
        let engine: AVAudioEngine
        let speech: AVAudioPlayerNode
        let cues: AVAudioPlayerNode
        let tapFormat: AVAudioFormat
    }

    private var running: Running?
    private var feed: (@Sendable (AVAudioPCMBuffer) -> Void)?
    private let detector = SpeechActivityDetector(minSilence: VoiceAudio.minSilence)
    private var observers: [any NSObjectProtocol] = []
    private var routeCheck: Task<Void, Never>?
    private var failedRestarts = 0
    /// Plays an earcon while the engine is off.
    private var standalonePlayer: AVAudioPlayer?

    var detectsSpeech: Bool { detector.isAvailable }

    // MARK: - Lifecycle

    func start(feed: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        self.feed = feed
        failedRestarts = 0
        detector.onSpeechStart = { [weak self] in self?.events.speechStarted() }
        detector.onSpeechEnd = { [weak self] in self?.events.speechEnded() }
        do {
            try resume()
        } catch {
            stop()
            throw error
        }
        observe()
        Task { [weak self] in
            await self?.detector.start()
            guard let self else { return }
            if self.feed == nil {
                self.detector.stop()
            } else if !self.detector.isAvailable {
                OCLog.error(.voice, "Silero didn't load: the end of a request is taken from the transcript")
            }
        }
    }

    func resume() throws {
        do {
            try AudioSessionManager.shared.configureForPocketMode()
        } catch {
            OCLog.error(.audio, "Couldn't set up the audio session: \(error: error)")
            throw VoiceAudioError.noMicrophone
        }
        try startEngine()
        refreshInput()
    }

    func pause() {
        routeCheck?.cancel()
        stopEngine()
    }

    func stop() {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers = []
        feed = nil
        pause()
        detector.stop()
        try? AudioSessionManager.shared.deactivate()
    }

    // MARK: - The engine

    private func startEngine() throws {
        stopEngine()
        detector.reset()
        do {
            running = try build(voiceProcessing: true)
        } catch {
            OCLog.error(.audio, "No voice processing: the reply may be heard by the microphone")
            running = try build(voiceProcessing: false)
        }
        let tap = running?.tapFormat
        OCLog.info(.audio, """
        Listening: voice processing \(isVoiceProcessingOn), \(Int(tap?.sampleRate ?? 0)) Hz, \
        \(Int(tap?.channelCount ?? 0)) channels
        """)
    }

    private func build(voiceProcessing: Bool) throws -> Running {
        guard let speechFormat, let feed else { throw VoiceAudioError.noMicrophone }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        if voiceProcessing {
            // On the input and the output at once, before anything is connected.
            try input.setVoiceProcessingEnabled(true)
        }
        let speech = AVAudioPlayerNode()
        let cues = AVAudioPlayerNode()
        var problem: (any Error)?
        var tapFormat: AVAudioFormat?
        // AVAudioEngine raises Objective-C exceptions when the microphone is taken.
        let exception = OVCatchException {
            for player in [speech, cues] {
                engine.attach(player)
                engine.connect(player, to: engine.mainMixerNode, format: speechFormat)
            }
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                problem = VoiceAudioError.noMicrophone
                return
            }
            tapFormat = format
            Self.installTap(on: input, format: format, detector: self.detector, feed: feed)
            engine.prepare()
            do {
                try engine.start()
            } catch {
                problem = error
            }
        }
        guard exception == nil, problem == nil, let tapFormat else {
            _ = OVCatchException {
                input.removeTap(onBus: 0)
                engine.stop()
            }
            if let problem {
                OCLog.error(.audio, "The audio engine didn't start: \(error: problem)")
            } else {
                OCLog.error(.audio, "The audio engine refused: \(exception ?? "", privacy: .private)")
            }
            throw VoiceAudioError.noMicrophone
        }
        isVoiceProcessingOn = input.isVoiceProcessingEnabled
        return Running(engine: engine, speech: speech, cues: cues, tapFormat: tapFormat)
    }

    /// Not on the main actor: the tap runs on an audio thread.
    private nonisolated static func installTap(
        on input: AVAudioInputNode,
        format: AVAudioFormat,
        detector: SpeechActivityDetector,
        feed: @escaping @Sendable (AVAudioPCMBuffer) -> Void
    ) {
        input.installTap(onBus: 0, bufferSize: 1_024, format: format) { buffer, _ in
            guard let mono = MonoBuffer.firstChannel(of: buffer) else { return }
            detector.feed(mono)
            feed(mono)
        }
    }

    private func stopEngine() {
        guard let running else { return }
        self.running = nil
        isVoiceProcessingOn = false
        _ = OVCatchException {
            running.speech.stop()
            running.cues.stop()
            running.engine.inputNode.removeTap(onBus: 0)
            running.engine.stop()
        }
    }

    // MARK: - Playing

    func play(_ buffer: AVAudioPCMBuffer, whenPlayed: @escaping @MainActor () -> Void) -> Bool {
        guard let running, running.engine.isRunning else { return false }
        return Self.schedule(buffer, on: running.speech, whenPlayed: whenPlayed)
    }

    func stopSpeech() {
        guard let running else { return }
        _ = OVCatchException { running.speech.stop() }
    }

    func play(_ earcon: Earcon) {
        if let running, running.engine.isRunning, let speechFormat, let buffer = earcon.buffer(format: speechFormat) {
            _ = Self.schedule(buffer, on: running.cues, whenPlayed: {})
            return
        }
        do {
            let player = try AVAudioPlayer(data: earcon.wav())
            standalonePlayer = player
            player.play()
        } catch {
            OCLog.error(.audio, "Couldn't play a sound: \(error: error)")
        }
    }

    private nonisolated static func schedule(
        _ buffer: AVAudioPCMBuffer, on player: AVAudioPlayerNode, whenPlayed: @escaping @MainActor () -> Void
    ) -> Bool {
        let exception = OVCatchException {
            // After the output's own delay, so it's when the sound was heard. On an audio thread, and
            // also when the player is stopped.
            player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { whenPlayed() }
                }
            }
            if !player.isPlaying {
                player.play()
            }
        }
        return exception == nil
    }

    // MARK: - Route changes and interruptions

    private func observe() {
        let names: [Notification.Name] = [
            AVAudioSession.routeChangeNotification, .AVAudioEngineConfigurationChange,
            AVAudioSession.mediaServicesWereResetNotification
        ]
        observers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkRouteSoon() }
            }
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let type = raw.flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            MainActor.assumeIsolated {
                guard let self else { return }
                switch type {
                case .began: self.events.interruptionBegan()
                case .ended: self.events.interruptionEnded()
                default: break
                }
            }
        })
    }

    /// A change of route comes as several notifications: look once they've settled.
    private func checkRouteSoon(after delay: Duration = .milliseconds(300)) {
        guard running != nil || failedRestarts > 0 else { return }
        routeCheck?.cancel()
        routeCheck = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.checkRoute()
        }
    }

    private func checkRoute() {
        guard feed != nil else { return }
        AudioSessionManager.shared.preferGlassesInput()
        refreshInput()
        if let running, running.engine.isRunning,
           running.engine.inputNode.outputFormat(forBus: 0) == running.tapFormat {
            return
        }
        do {
            try startEngine()
            failedRestarts = 0
            refreshInput()
            events.playbackLost()
        } catch {
            failedRestarts += 1
            guard failedRestarts < Self.restartLimit else {
                failedRestarts = 0
                events.failed()
                return
            }
            checkRouteSoon(after: .seconds(1))
        }
    }

    private func refreshInput() {
        let name = AVAudioSession.sharedInstance().currentRoute.inputs.first?.portName ?? "No microphone"
        guard name != inputName else { return }
        inputName = name
        events.inputChanged()
    }
}
