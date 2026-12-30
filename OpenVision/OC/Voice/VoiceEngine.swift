// OpenVision OC - VoiceEngine.swift
// Pocket mode's audio engine and session (docs/fork/PLAN.md section 7; docs/fork/DECISIONS.md 106).
// VoiceEngineHost does everything to them on one serial queue, never on the main thread: starting takes
// up to a second, and releasing an engine waits for the engine's own queue. VoiceAudio decides when.

import AVFoundation
import Foundation
import OVCore

/// What became of a sound.
enum PlayOutcome: Sendable {
    /// It was heard to its end, or `stopSpeech` cut it.
    case played
    /// The engine was stopped or replaced under it, or wasn't running.
    case lost
}

/// One engine, from start to stop. Used only on the host's queue.
protocol VoiceEngineUnit: AnyObject {
    /// What posts AVAudioEngineConfigurationChange for this engine.
    var notifier: AnyObject { get }
    /// It runs, and the microphone's sound arrives.
    var isRunning: Bool { get }
    var isVoiceProcessingOn: Bool { get }
    /// The input still has the format it was built for.
    var hasCurrentFormat: Bool { get }
    /// "16000 Hz, 1 channels", for the log.
    var summary: String { get }
    /// What voice processing does to other apps' sound, as the engine reports it. Nil without it.
    var otherAudio: String? { get }

    func startAgain() throws
    func play(_ buffer: AVAudioPCMBuffer, on player: VoicePlayer, whenDone: @escaping @Sendable (PlayOutcome) -> Void)
    func stopSpeech()
    func stop()
}

enum VoicePlayer {
    case speech, cues
}

/// How much voice processing lowers other apps' sound, such as a video's (docs/fork/DECISIONS.md 132).
enum OtherAudio {
    typealias Ducking = AVAudioVoiceProcessingOtherAudioDuckingConfiguration

    /// Advanced: only while you or the app speak, not for as long as the microphone is on. The minimum:
    /// the most that is left of the other app.
    static let ducking = Ducking(enableAdvancedDucking: true, duckingLevel: .min)

    static func summary(_ ducking: Ducking) -> String {
        let level = switch ducking.duckingLevel {
        case .default: "default"
        case .min: "minimum"
        case .mid: "medium"
        case .max: "maximum"
        @unknown default: "unknown"
        }
        return "advanced ducking \(ducking.enableAdvancedDucking.boolValue ? "on" : "off"), \(level) level"
    }
}

/// The audio session, as Pocket mode uses it. Its calls can take a while, so they run on the host's queue.
struct PocketAudioSession: Sendable {
    /// With upstream's options, or the fork's own (docs/fork/DECISIONS.md 121).
    var activate: @Sendable (_ withUpstreamOptions: Bool) throws -> Void
    var deactivate: @Sendable () -> Void
    /// Makes the glasses the input when iOS offers them, and the phone's speaker the output when it doesn't.
    var preferGlasses: @Sendable () -> Void
    var devices: @Sendable () -> AudioRestartPolicy.Devices
    /// The microphone's name, for the screen only.
    var inputName: @Sendable () -> String
    /// The input is a Bluetooth hands-free microphone: the glasses'.
    var isHandsFree: @Sendable () -> Bool = { false }
    /// The sound goes to the glasses or another headset.
    var isPrivate: @Sendable () -> Bool = { false }
}

final class VoiceEngineHost: @unchecked Sendable {
    typealias Feed = @Sendable (AVAudioPCMBuffer) -> Void
    typealias Make = @Sendable (_ voiceProcessing: Bool, _ feed: @escaping Feed) throws -> any VoiceEngineUnit

    struct Started: Sendable {
        let isVoiceProcessingOn: Bool
        let summary: String
        let otherAudio: String?
        /// The input was the glasses just before the start.
        let wasHandsFree: Bool

        init(_ unit: any VoiceEngineUnit, wasHandsFree: Bool) {
            isVoiceProcessingOn = unit.isVoiceProcessingOn
            summary = unit.summary
            otherAudio = unit.otherAudio
            self.wasHandsFree = wasHandsFree
        }
    }

    struct Status: Sendable {
        let reading: AudioRestartPolicy.Reading
        let inputName: String
        let isHandsFree: Bool
        let isPrivate: Bool
    }

    private let queue: DispatchQueue
    private let session: PocketAudioSession
    private let make: Make
    private let releaseDelay: Double
    // Everything below is used only on `queue`.
    private var unit: (any VoiceEngineUnit)?
    private var observer: (any NSObjectProtocol)?
    /// Plays an earcon while the engine is off.
    private var standalonePlayer: AVAudioPlayer?
    /// The session is about to be let go, once the stopped cue was heard.
    private var isClosing = false
    private var closings = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(
        session: PocketAudioSession,
        make: @escaping Make,
        queue: DispatchQueue = AudioEngineQueue.shared,
        releaseDelay: Double = AudioEngineQueue.graceBeforeRelease
    ) {
        self.session = session
        self.make = make
        self.queue = queue
        self.releaseDelay = releaseDelay
    }

    /// On the main actor, like everything that waits for it, so that the work is queued before the caller
    /// lets go of the main thread. Otherwise a `stop` in between is overtaken, and the microphone stays on.
    @MainActor
    private func run<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result(catching: work)) }
        }
    }

    // MARK: - Engine

    @MainActor
    func activateSession(withUpstreamOptions: Bool) async throws {
        try await run {
            self.closed()
            try self.session.activate(withUpstreamOptions)
        }
    }

    /// Replaces the engine. `onChange` runs on the engine's own queue when its configuration changes.
    @MainActor
    func build(
        voiceProcessing: Bool, feed: @escaping Feed, onChange: @escaping @Sendable () -> Void
    ) async throws -> Started {
        try await run {
            self.dropEngine()
            let wasHandsFree = self.session.isHandsFree()
            let unit = try self.make(voiceProcessing, feed)
            self.unit = unit
            // This engine's own notifications only.
            self.observer = AudioNotifications.observe(.AVAudioEngineConfigurationChange, object: unit.notifier) { _ in
                onChange()
            }
            return Started(unit, wasHandsFree: wasHandsFree)
        }
    }

    @MainActor
    func startAgain() async throws -> Started {
        try await run {
            guard let unit = self.unit else { throw VoiceAudioError.noMicrophone }
            let wasHandsFree = self.session.isHandsFree()
            try unit.startAgain()
            return Started(unit, wasHandsFree: wasHandsFree)
        }
    }

    /// The engine and the route now, with the glasses preferred.
    @MainActor
    func status() async -> Status? {
        try? await run {
            self.session.preferGlasses()
            return Status(
                reading: .init(
                    devices: self.session.devices(),
                    isRunning: self.unit?.isRunning ?? false,
                    canStartAgain: self.unit?.hasCurrentFormat ?? false
                ),
                inputName: self.session.inputName(),
                isHandsFree: self.session.isHandsFree(),
                isPrivate: self.session.isPrivate()
            )
        }
    }

    /// After everything asked for before it. The microphone goes at once; `cue` plays without it, before
    /// the session goes too.
    func stop(deactivatingSession: Bool, playing cue: Earcon? = nil) {
        queue.async {
            self.dropEngine()
            let seconds = cue.map { self.playAlone($0) } ?? 0
            guard deactivatingSession else { return }
            self.closings += 1
            self.isClosing = true
            let mine = self.closings
            guard seconds > 0 else {
                self.close(mine)
                return
            }
            self.queue.asyncAfter(deadline: .now() + seconds + Self.outputDelay) { self.close(mine) }
        }
    }

    /// How much later than it was played a sound can be heard, over Bluetooth.
    private static let outputDelay = 0.3

    private func close(_ closing: Int) {
        // Listening began again meanwhile, or stopped once more.
        guard isClosing, closing == closings else { return }
        session.deactivate()
        closed()
    }

    private func closed() {
        isClosing = false
        waiters.forEach { $0.resume() }
        waiters = []
    }

    /// Returns once everything asked for before it is done, and the session was let go.
    @MainActor
    func finished() async {
        await withCheckedContinuation { continuation in
            queue.async {
                if self.isClosing {
                    self.waiters.append(continuation)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    private func dropEngine() {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
        observer = nil
        guard let unit else { return }
        self.unit = nil
        unit.stop()
        AudioEngineQueue.release(unit, on: queue, after: releaseDelay)
    }

    // MARK: - Playing

    func playSpeech(_ buffer: AVAudioPCMBuffer, whenDone: @escaping @Sendable (PlayOutcome) -> Void) {
        let buffer = Unchecked(buffer)
        queue.async {
            guard let unit = self.unit, unit.isRunning else {
                whenDone(.lost)
                return
            }
            unit.play(buffer.value, on: .speech, whenDone: whenDone)
        }
    }

    func stopSpeech() {
        queue.async { self.unit?.stopSpeech() }
    }

    func play(_ earcon: Earcon, format: AVAudioFormat?) {
        let format = Unchecked(format)
        queue.async {
            if let unit = self.unit, unit.isRunning, let buffer = format.value.flatMap({ earcon.buffer(format: $0) }) {
                unit.play(buffer, on: .cues, whenDone: { _ in })
                return
            }
            _ = self.playAlone(earcon)
        }
    }

    /// Without the engine. Returns how long it takes, or 0 when iOS doesn't play it.
    private func playAlone(_ earcon: Earcon) -> Double {
        do {
            let player = try AVAudioPlayer(data: earcon.wav())
            standalonePlayer = player
            return player.play() ? player.duration : 0
        } catch {
            OCLog.error(.audio, "Couldn't play a sound: \(error: error)")
            return 0
        }
    }
}

// MARK: - The real engine

/// One AVAudioEngine with the microphone's tap and two players. Everything the app says plays through
/// it, because voice processing removes from the microphone only what its own engine plays.
final class AppleVoiceEngine: VoiceEngineUnit {
    /// No sound from the microphone for this long means it's gone, whatever the engine says.
    private static let silenceLimit = 1.0

    private let engine = AVAudioEngine()
    private let speech = AVAudioPlayerNode()
    private let cues = AVAudioPlayerNode()
    private let format: AVAudioFormat
    private let life = Life()

    /// Shared with the audio threads.
    private final class Life: @unchecked Sendable {
        private let lock = NSLock()
        private var isOver = false
        private var lastSound = ProcessInfo.processInfo.systemUptime

        var hasEnded: Bool { lock.withLock { isOver } }
        var silence: Double { lock.withLock { ProcessInfo.processInfo.systemUptime - lastSound } }

        func heard() { lock.withLock { lastSound = ProcessInfo.processInfo.systemUptime } }
        func end() { lock.withLock { isOver = true } }
    }

    var notifier: AnyObject { engine }
    var isRunning: Bool { engine.isRunning && life.silence < Self.silenceLimit }
    var isVoiceProcessingOn: Bool { engine.inputNode.isVoiceProcessingEnabled }
    var hasCurrentFormat: Bool { engine.inputNode.outputFormat(forBus: 0) == format }
    var summary: String { "\(Int(format.sampleRate)) Hz, \(format.channelCount) channels" }
    var otherAudio: String? {
        isVoiceProcessingOn ? OtherAudio.summary(engine.inputNode.voiceProcessingOtherAudioDuckingConfiguration) : nil
    }

    /// Builds and starts it. `feed` gets the microphone's first channel, on an audio thread.
    init(voiceProcessing: Bool, playing playerFormat: AVAudioFormat?, feed: @escaping VoiceEngineHost.Feed) throws {
        do {
            format = try Self.prepare(engine.inputNode, voiceProcessing: voiceProcessing)
        } catch {
            AudioEngineQueue.release(engine)
            throw error
        }
        do {
            try connect(playerFormat, feed: feed)
            try startAgain()
        } catch {
            stop()
            AudioEngineQueue.release(engine)
            throw error
        }
    }

    /// The input's format. In the middle of a route change, or while a call has the microphone, there's none.
    private static func prepare(_ input: AVAudioInputNode, voiceProcessing: Bool) throws -> AVAudioFormat {
        if voiceProcessing {
            // On the input and the output at once, before anything is connected.
            try input.setVoiceProcessingEnabled(true)
            input.voiceProcessingOtherAudioDuckingConfiguration = OtherAudio.ducking
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw VoiceAudioError.noMicrophone }
        return format
    }

    private func connect(_ playerFormat: AVAudioFormat?, feed: @escaping VoiceEngineHost.Feed) throws {
        let life = life
        try Self.catching { [self] in
            for player in [speech, cues] {
                engine.attach(player)
                engine.connect(player, to: engine.mainMixerNode, format: playerFormat)
            }
            engine.inputNode.installTap(onBus: 0, bufferSize: 1_024, format: format) { buffer, _ in
                life.heard()
                if let mono = MonoBuffer.firstChannel(of: buffer) { feed(mono) }
            }
        }
    }

    func startAgain() throws {
        life.heard()
        try Self.catching { [self] in
            engine.prepare()
            try engine.start()
        }
    }

    /// AVAudioEngine raises Objective-C exceptions when the microphone is taken.
    private static func catching(_ work: @escaping () throws -> Void) throws {
        var problem: (any Error)?
        let exception = OVCatchException {
            do {
                try work()
            } catch {
                problem = error
            }
        }
        if let problem { throw problem }
        if let exception {
            OCLog.error(.audio, "The audio engine refused: \(exception, privacy: .private)")
            throw VoiceAudioError.noMicrophone
        }
    }

    func play(_ buffer: AVAudioPCMBuffer, on player: VoicePlayer, whenDone: @escaping @Sendable (PlayOutcome) -> Void) {
        let node = player == .speech ? speech : cues
        let life = life
        do {
            try Self.catching {
                // After the output's own delay, so it's when the sound was heard. On an audio thread, and
                // also when the player is stopped.
                node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in
                    whenDone(life.hasEnded ? .lost : .played)
                }
                if !node.isPlaying { node.play() }
            }
        } catch {
            whenDone(.lost)
        }
    }

    func stopSpeech() {
        try? Self.catching { [speech] in speech.stop() }
    }

    func stop() {
        life.end()
        try? Self.catching { [self] in
            speech.stop()
            cues.stop()
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
    }
}
