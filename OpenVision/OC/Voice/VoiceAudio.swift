// OpenVision OC - VoiceAudio.swift
// Pocket mode's microphone and speaker (docs/fork/PLAN.md section 7), as the main actor sees them. It
// follows the route and decides when the engine is started again (OVCore's AudioRestartPolicy); the
// engine itself lives in VoiceEngineHost, on its own queue, so nothing here waits for it. The
// microphone's first channel goes to the recognizer and to Silero (upstream's SpeechActivityDetector).

import AVFoundation
import Foundation
import OVCore

/// What PocketModeController needs from the microphone and the speaker.
@MainActor
protocol PocketAudio: AnyObject {
    /// True when iOS removes the app's own sound from the microphone.
    var isVoiceProcessingOn: Bool { get }
    /// What voice processing does to other apps' sound, for Diagnostics.
    var otherAudio: String? { get }
    /// The microphone in use, by name: for the screen only.
    var inputName: String { get }
    /// The microphone in use is a Bluetooth hands-free one: the glasses'.
    var usesGlasses: Bool { get }
    /// The sound goes to the glasses or another headset, so nobody else hears it. False while the route
    /// changes.
    var isPrivate: Bool { get }
    /// True once Silero is loaded and says when you speak.
    var detectsSpeech: Bool { get }
    var events: PocketAudioEvents { get set }

    /// Returns once it listens. `feed` gets the microphone's first channel, off the main thread. Throws
    /// CancellationError when it was stopped meanwhile.
    func start(feed: @escaping @Sendable (AVAudioPCMBuffer) -> Void) async throws
    /// Lets the microphone go and plays `cue`.
    func pause(playing cue: Earcon?)
    /// Tries for a few seconds. `whenDone` hears whether the microphone is back, unless listening was
    /// paused or stopped meanwhile.
    func resume(whenDone: @escaping @MainActor (_ isBack: Bool) -> Void)
    /// Lets everything go, after `cue`.
    func stop(playing cue: Earcon?)
    /// Returns once a stopped microphone is free for others.
    func released() async
    func play(_ earcon: Earcon)
}

struct PocketAudioEvents {
    var speechStarted: @MainActor () -> Void = {}
    var speechEnded: @MainActor () -> Void = {}
    var inputChanged: @MainActor () -> Void = {}
    /// The route is changing: the sound can come from somewhere else.
    var routeChanged: @MainActor () -> Void = {}
    /// The glasses' Bluetooth went, and another microphone took over.
    var glassesLost: @MainActor () -> Void = {}
    /// The engine was started again: what was playing is gone.
    var playbackLost: @MainActor () -> Void = {}
    var interruptionBegan: @MainActor () -> Void = {}
    var interruptionEnded: @MainActor () -> Void = {}
    /// The microphone couldn't be started again.
    var failed: @MainActor () -> Void = {}
    /// Whether a short gap in listening would go unnoticed now.
    var isQuiet: @MainActor () -> Bool = { true }
}

/// Where SentenceSpeaker plays.
@MainActor
protocol SpeechOutput: AnyObject {
    var speechFormat: AVAudioFormat? { get }
    /// `whenDone` runs once. After `.lost`, `playbackLost` follows if listening goes on.
    func play(_ buffer: AVAudioPCMBuffer, whenDone: @escaping @MainActor (PlayOutcome) -> Void)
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
    enum Timing {
        /// Silence Silero waits for before it says speech ended: one of its 256 ms steps.
        static let minSilence = 0.25
        /// A route has settled after this long without a notification.
        static let quiet = Duration.milliseconds(300)
        /// A route that keeps changing is looked at anyway after this long, so it can't leave Pocket
        /// mode deaf.
        static let settleLimit = Duration.seconds(3)
        /// A second look after a start, once the microphone's sound should have come.
        static let secondLook = Duration.seconds(2)
        /// How often to ask whether it's quiet enough to try voice processing again.
        static let quietPoll = Duration.seconds(1)
        /// How long, and how often, it tries to get the microphone back after an interruption.
        static let resumeLimit = Duration.seconds(5)
        static let resumeAgain = Duration.seconds(1)
        /// iOS can move the route off the glasses when voice processing starts, and back within this long.
        static let ownChange = Duration.seconds(2)
    }

    var events = PocketAudioEvents()
    private(set) var isVoiceProcessingOn = false
    private(set) var otherAudio: String?
    private(set) var inputName = ""
    private(set) var usesGlasses = false
    private var hasPrivateOutput = false
    var isPrivate: Bool { hasPrivateOutput && isWanted && !isStarting && watch == nil }
    let speechFormat = VoiceAudio.playerFormat

    private nonisolated static let playerFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false
    )

    private let host: VoiceEngineHost
    private let clock: any Clock<Duration>
    private let now: @MainActor () -> Duration
    private let detector: SpeechActivityDetector?
    private let usesUpstreamOptions: @MainActor () -> Bool
    private var policy = AudioRestartPolicy()
    private var feed: VoiceEngineHost.Feed?
    private var observers: [any NSObjectProtocol] = []

    /// Goes up when listening is asked for or no longer wanted: work begun before that ends.
    private var epoch = 0
    private var isWanted = false
    /// The engine is being started, or started again.
    private var isStarting = false
    /// Goes up with every notification.
    private var changes = 0
    /// When voice processing last started on the glasses.
    private var ownStart: Duration?
    /// The route or the engine changed because of that.
    private var hasOwnChange = false
    private var needsSession = false
    private var hasLostPlayback = false
    /// Sounds asked for while the engine was starting.
    private var waitingCues: [Earcon] = []
    private var watch: Task<Void, Never>?
    private var secondLook: Task<Void, Never>?
    private var voiceProcessingRetry: Task<Void, Never>?

    init(
        host: VoiceEngineHost,
        clock: any Clock<Duration>,
        now: @escaping @MainActor () -> Duration,
        detector: SpeechActivityDetector? = SpeechActivityDetector(minSilence: Timing.minSilence),
        usesUpstreamOptions: @escaping @MainActor () -> Bool = { false }
    ) {
        self.usesUpstreamOptions = usesUpstreamOptions
        self.host = host
        self.clock = clock
        self.now = now
        self.detector = detector
    }

    static func live(
        clock: any Clock<Duration>,
        now: @escaping @MainActor () -> Duration,
        usesUpstreamOptions: @escaping @MainActor () -> Bool
    ) -> VoiceAudio {
        let host = VoiceEngineHost(session: .live()) { voiceProcessing, feed in
            try AppleVoiceEngine(voiceProcessing: voiceProcessing, playing: playerFormat, feed: feed)
        }
        return VoiceAudio(host: host, clock: clock, now: now, usesUpstreamOptions: usesUpstreamOptions)
    }

    var detectsSpeech: Bool { detector?.isAvailable ?? false }

    // MARK: - Lifecycle

    func start(feed: @escaping @Sendable (AVAudioPCMBuffer) -> Void) async throws {
        let detector = detector
        self.feed = { buffer in
            detector?.feed(buffer)
            feed(buffer)
        }
        detector?.onSpeechStart = { [weak self] in self?.events.speechStarted() }
        detector?.onSpeechEnd = { [weak self] in self?.events.speechEnded() }
        let mine = begin()
        observe()
        do {
            try await bringUp(mine)
        } catch {
            if epoch == mine { stop(playing: nil) }
            throw error
        }
        Task { await self.startDetector() }
    }

    private func startDetector() async {
        guard let detector else { return }
        await detector.start()
        if feed == nil {
            detector.stop()
        } else if !detector.isAvailable {
            OCLog.error(.voice, "Silero didn't load: the end of a request is taken from the transcript")
        }
    }

    func resume(whenDone: @escaping @MainActor (_ isBack: Bool) -> Void) {
        let mine = begin()
        Task {
            let limit = now() + Timing.resumeLimit
            while true {
                do {
                    try await bringUp(mine)
                    try check(mine)
                    whenDone(true)
                    return
                } catch {
                    // Paused or stopped meanwhile: nobody is waiting for this.
                    guard epoch == mine else { return }
                }
                guard now() < limit else { break }
                try? await clock.sleep(for: Timing.resumeAgain)
                guard epoch == mine else { return }
                policy = AudioRestartPolicy()
            }
            pause(playing: nil)
            whenDone(false)
        }
    }

    func pause(playing cue: Earcon?) {
        end()
        host.stop(deactivatingSession: false, playing: cue)
    }

    func stop(playing cue: Earcon?) {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers = []
        feed = nil
        end()
        host.stop(deactivatingSession: true, playing: cue)
        detector?.stop()
    }

    func released() async {
        await host.finished()
    }

    private func begin() -> Int {
        end()
        isWanted = true
        isStarting = true
        policy = AudioRestartPolicy()
        return epoch
    }

    private func end() {
        epoch += 1
        isWanted = false
        isStarting = false
        isVoiceProcessingOn = false
        otherAudio = nil
        hasPrivateOutput = false
        needsSession = false
        ownStart = nil
        hasOwnChange = false
        hasLostPlayback = false
        waitingCues = []
        for task in [watch, secondLook, voiceProcessingRetry] {
            task?.cancel()
        }
        watch = nil
        secondLook = nil
        voiceProcessingRetry = nil
    }

    // MARK: - Starting

    private func bringUp(_ mine: Int) async throws {
        do {
            try await host.activateSession(withUpstreamOptions: usesUpstreamOptions())
        } catch {
            OCLog.error(.audio, "Couldn't set up the audio session: \(error: error)")
            throw VoiceAudioError.noMicrophone
        }
        try check(mine)
        try await carryOut(.rebuild(voiceProcessing: true), why: "start", mine)
        if let status = await host.status() {
            try check(mine)
            show(status)
        }
        look()
    }

    private func check(_ mine: Int) throws {
        guard epoch == mine else { throw CancellationError() }
    }

    /// Starts the engine as `first` says, and as the policy says after a start that fails, until it runs.
    private func carryOut(_ first: AudioRestartPolicy.Decision, why: String, _ mine: Int) async throws {
        isStarting = true
        var decision = first
        var why = why
        while true {
            var isNotReady = false
            do {
                try await attempt(decision, why: why, mine)
                break
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try check(mine)
                OCLog.error(.audio, "The audio engine didn't start: \(error: error)")
                guard decision != .giveUp else { throw error }
                isNotReady = error is VoiceAudioError && decision != .rebuild(voiceProcessing: false)
            }
            // Right after a route change the microphone can't always be opened yet. That says nothing about
            // voice processing.
            let wait = isNotReady ? policy.waitForMicrophone(at: now()) : nil
            if let wait { try await clock.sleep(for: wait) }
            try await settle()
            try check(mine)
            guard let status = try await settledStatus(mine) else { throw VoiceAudioError.noMicrophone }
            if wait != nil {
                decision = .rebuild(voiceProcessing: true)
                why = "the microphone wasn't ready"
            } else {
                if isNotReady { policy.voiceProcessingFailed(on: status.reading.devices) }
                decision = policy.decide(status.reading, at: now())
                why = "it didn't start"
            }
        }
        isStarting = false
        for cue in waitingCues {
            host.play(cue, format: speechFormat)
        }
        waitingCues = []
        secondLook?.cancel()
        secondLook = after(Timing.secondLook) { $0.look() }
    }

    private func attempt(_ decision: AudioRestartPolicy.Decision, why: String, _ mine: Int) async throws {
        let started: VoiceEngineHost.Started
        ownStart = nil
        hasOwnChange = false
        switch decision {
        case .keep:
            return
        case .giveUp:
            throw VoiceAudioError.noMicrophone
        case .startAgain:
            started = try await host.startAgain()
        case .rebuild(let voiceProcessing):
            guard let feed else { throw VoiceAudioError.noMicrophone }
            detector?.reset()
            started = try await host.build(voiceProcessing: voiceProcessing, feed: feed) { [weak self] in
                // On the engine's own queue: pass it on, and never wait.
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.engineChanged(mine) }
                }
            }
        }
        // `stop` and `pause` queue their own stop after this start.
        try check(mine)
        isVoiceProcessingOn = started.isVoiceProcessingOn
        otherAudio = started.otherAudio
        if started.isVoiceProcessingOn, started.wasHandsFree {
            ownStart = now()
            usesGlasses = true
        }
        OCLog.info(.audio, """
        Listening (\(why, privacy: .public)): voice processing \(started.isVoiceProcessingOn), \
        \(started.summary, privacy: .public), other apps: \(started.otherAudio ?? "not lowered", privacy: .public)
        """)
        if !started.isVoiceProcessingOn {
            OCLog.error(.audio, "No voice processing: the reply may be heard by the microphone")
        }
    }

    private func after(_ delay: Duration, _ action: @escaping @MainActor (VoiceAudio) -> Void) -> Task<Void, Never> {
        Task { [weak self, clock] in
            try? await clock.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            action(self)
        }
    }
}

// MARK: - Route changes and interruptions

extension VoiceAudio {
    private func observe() {
        observers = [
            AudioNotifications.observeOnMain(AVAudioSession.routeChangeNotification) { [weak self] in
                self?.routeChanged()
            },
            AudioNotifications.observeOnMain(AVAudioSession.mediaServicesWereResetNotification) { [weak self] in
                self?.needsSession = true
                self?.routeChanged()
            },
            AudioNotifications.observe(AVAudioSession.interruptionNotification) { [weak self] note in
                let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                let type = raw.flatMap(AVAudioSession.InterruptionType.init(rawValue:))
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        switch type {
                        case .began: self?.events.interruptionBegan()
                        case .ended: self?.events.interruptionEnded()
                        default: break
                        }
                    }
                }
            }
        ]
    }

    private func engineChanged(_ mine: Int) {
        guard epoch == mine else { return }
        routeChanged()
    }

    private func routeChanged() {
        guard isWanted else { return }
        changes += 1
        events.routeChanged()
        if isOwnChangeLikely, !hasOwnChange {
            hasOwnChange = true
            OCLog.info(.audio, "The route or the engine changed just after voice processing started on the glasses")
        }
        look()
    }

    /// Waits until no notification has come for a moment, or for `settleLimit`.
    private func settle() async throws {
        let start = now()
        while now() - start < Timing.settleLimit {
            let seen = changes
            try await clock.sleep(for: Timing.quiet)
            if changes == seen { return }
        }
    }

    /// Voice processing has just started on the glasses.
    private var isOwnChangeLikely: Bool {
        ownStart.map { now() - $0 < Timing.ownChange } ?? false
    }

    /// The engine and the route. When voice processing's own start has thrown the route off the glasses, not
    /// before they are back, or have had their time (docs/fork/DECISIONS.md 120).
    private func settledStatus(_ mine: Int) async throws -> VoiceEngineHost.Status? {
        var status = await host.status()
        try check(mine)
        while let latest = status, !latest.isHandsFree, isOwnChangeLikely {
            try await clock.sleep(for: Timing.quiet)
            try check(mine)
            status = await host.status()
            try check(mine)
        }
        return status
    }

    /// Looks at the route and the engine once they've settled. One at a time; what changes meanwhile is
    /// looked at next.
    private func look() {
        guard isWanted, !isStarting, watch == nil else { return }
        let mine = epoch
        watch = Task { [weak self] in
            var seen = -1
            while let self, self.epoch == mine, seen != self.changes {
                do {
                    try await self.settle()
                    seen = self.changes
                    try await self.lookNow(mine)
                } catch {
                    guard self.epoch == mine else { return }
                    self.watch = nil
                    self.events.failed()
                    return
                }
            }
            if let self, self.epoch == mine { self.watch = nil }
        }
    }

    private func lookNow(_ mine: Int) async throws {
        try check(mine)
        if needsSession {
            needsSession = false
            try await host.activateSession(withUpstreamOptions: usesUpstreamOptions())
            try check(mine)
        }
        let isOwn = hasOwnChange
        hasOwnChange = false
        guard let status = try await settledStatus(mine) else { return }
        let hadGlasses = usesGlasses
        show(status)
        let decision = policy.decide(status.reading, at: now(), afterOwnStart: isOwn && status.isHandsFree)
        if decision != .keep {
            OCLog.count(.audioRestarts)
            let stop = isOwn ? "voice processing's own start had stopped it" : "the engine had stopped"
            let why = status.reading.isRunning ? "another device" : stop
            try await restart(decision, why: why, mine)
        } else if isVoiceProcessingOn {
            policy.voiceProcessingHolds()
        }
        if hadGlasses, !usesGlasses { events.glassesLost() }
        if hasLostPlayback {
            hasLostPlayback = false
            events.playbackLost()
        }
        retryVoiceProcessingLater()
    }

    private func restart(_ decision: AudioRestartPolicy.Decision, why: String, _ mine: Int) async throws {
        isVoiceProcessingOn = false
        otherAudio = nil
        try await carryOut(decision, why: why, mine)
        if let status = await host.status() {
            try check(mine)
            show(status)
        }
        hasLostPlayback = true
    }

    /// An engine that runs without voice processing gets another try, while nobody is speaking.
    private func retryVoiceProcessingLater() {
        guard !isVoiceProcessingOn, voiceProcessingRetry == nil, let delay = policy.nextVoiceProcessingRetry() else {
            return
        }
        let mine = epoch
        voiceProcessingRetry = Task { [weak self, clock] in
            try? await clock.sleep(for: delay)
            while let self, self.epoch == mine, self.watch != nil || self.isStarting || !self.events.isQuiet() {
                try? await clock.sleep(for: Timing.quietPoll)
            }
            guard let self, !Task.isCancelled, self.epoch == mine else { return }
            self.voiceProcessingRetry = nil
            guard !self.isVoiceProcessingOn else { return }
            self.retryVoiceProcessing(mine)
        }
    }

    private func retryVoiceProcessing(_ mine: Int) {
        // As `watch`, so that a look waits its turn.
        watch = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.restart(.rebuild(voiceProcessing: true), why: "voice processing again", mine)
            } catch {
                guard self.epoch == mine else { return }
                self.watch = nil
                self.events.failed()
                return
            }
            self.watch = nil
            self.look()
        }
    }

    private func show(_ status: VoiceEngineHost.Status) {
        hasPrivateOutput = status.isPrivate
        // They are only away for a moment: taking them off must still pause.
        guard status.isHandsFree || !isOwnChangeLikely else { return }
        usesGlasses = status.isHandsFree
        guard status.inputName != inputName else { return }
        inputName = status.inputName
        events.inputChanged()
    }
}

// MARK: - Playing

extension VoiceAudio {
    func play(_ buffer: AVAudioPCMBuffer, whenDone: @escaping @MainActor (PlayOutcome) -> Void) {
        let mine = epoch
        host.playSpeech(buffer) { [weak self] outcome in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if outcome == .lost { self?.lostPlayback(mine) }
                    whenDone(outcome)
                }
            }
        }
    }

    private func lostPlayback(_ mine: Int) {
        guard epoch == mine, isWanted else { return }
        hasLostPlayback = true
        look()
    }

    func stopSpeech() {
        host.stopSpeech()
    }

    func play(_ earcon: Earcon) {
        if isStarting {
            waitingCues.append(earcon)
        } else {
            host.play(earcon, format: speechFormat)
        }
    }
}
