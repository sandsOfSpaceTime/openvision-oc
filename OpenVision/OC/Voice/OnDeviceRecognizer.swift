// OpenVision OC - OnDeviceRecognizer.swift
// Pocket mode's speech recognition, on the phone only (docs/fork/PLAN.md section 7): SpeechAnalyzer
// with SpeechTranscriber or DictationTranscriber, else SFSpeechRecognizer with
// requiresOnDeviceRecognition, in the order RecognizerPlan gives. With none it throws, and nothing
// listens. When a better one didn't start, it is tried again while Pocket mode runs (decision 113).
// The engines are in RecognizerSessions.swift and their models in SpeechModels.swift.
//
// The vocabulary list goes to every engine, but Apple documents it only for DictationTranscriber and
// SFSpeechRecognizer: SpeechTranscriber ignores it.

import AVFoundation
import OVCore

/// Where an utterance starts: how much audio came before it, and its task when it has its own.
struct UtteranceStart: Equatable {
    var position: Duration
    var task: Int?
}

/// What PocketModeController needs from the recognizer.
@MainActor
protocol PocketRecognizer: AnyObject {
    var onPiece: (@MainActor (UtteranceTranscript.Piece) -> Void)? { get set }
    /// It stopped by itself and can't go on.
    var onFailure: (@MainActor () -> Void)? { get set }
    /// Another engine took over.
    var onChange: (@MainActor (RecognizerPlan.Candidate) -> Void)? { get set }
    /// Whether another engine may take over now: nobody is speaking, and nothing depends on it.
    var isQuiet: @MainActor () -> Bool { get set }
    /// Takes the microphone's audio, on any thread.
    var feed: @Sendable (AVAudioPCMBuffer) -> Void { get }

    /// Starts the first engine that runs on this phone, and returns it. `onStatus` says what it waits
    /// for, such as a download. Throws `RecognizerError.notOnDevice` when there's none.
    func start(
        _ preference: RecognizerPlan.Preference, phrases: [String], onStatus: @escaping @MainActor (String?) -> Void
    ) async throws -> RecognizerPlan.Candidate
    /// Asks for the final text of what was said so far.
    func finalize()
    /// What was said so far doesn't matter any more.
    func startUtterance() -> UtteranceStart
    /// Somebody spoke, several times, and no words came.
    func speechWentUnheard()
    func stop()
}

enum RecognizerError: LocalizedError {
    case notOnDevice

    var errorDescription: String? {
        "This phone can't recognise English speech on the device, so Pocket mode doesn't listen. "
            + "Connect to Wi-Fi once, so iOS can download its speech model, then try again."
    }
}

@MainActor
final class OnDeviceRecognizer: PocketRecognizer {
    /// An engine that ends by itself is started again, up to this often in `restartWindow` seconds.
    private static let restartLimit = 5
    private static let restartWindow = 600.0
    /// How long an engine whose model iOS calls missing gets to start anyway.
    static let doubtfulStart = Duration.seconds(2)
    /// When a better engine is tried again: 30 s, 2 min and 10 min after the start.
    static let returnWaits: [Duration] = [.seconds(30), .seconds(90), .seconds(480)]
    static let quietCheck = Duration.seconds(1)

    var onPiece: (@MainActor (UtteranceTranscript.Piece) -> Void)?
    var onFailure: (@MainActor () -> Void)?
    var onChange: (@MainActor (RecognizerPlan.Candidate) -> Void)?
    var isQuiet: @MainActor () -> Bool = { false }

    private let models: SpeechModels
    private let engines: any RecognizerEngines
    private let clock: any Clock<Duration>
    private let inlet = AudioInlet()

    private var candidates: [RecognizerPlan.Candidate] = []
    private var running: Running?
    private var phrases: [String] = []
    private var restarts: [Date] = []
    private var returning: Task<Void, Never>?
    /// Goes up with every start and stop, so what an old one still opens is dropped.
    private var run = 0
    private var lastSession = 0
    private var lastTask = 0

    private struct Running {
        let id: Int
        let candidate: RecognizerPlan.Candidate
        let session: any RecognizerSession
        /// iOS said that its model is missing.
        let isDoubtful: Bool
    }

    private struct TookTooLong: LocalizedError {
        var errorDescription: String? { "The recognizer didn't start in time." }
    }

    init(models: SpeechModels, engines: any RecognizerEngines, clock: any Clock<Duration>) {
        self.models = models
        self.engines = engines
        self.clock = clock
    }

    static func live() -> OnDeviceRecognizer {
        OnDeviceRecognizer(models: .shared, engines: LiveRecognizerEngines(), clock: ContinuousClock())
    }

    var feed: @Sendable (AVAudioPCMBuffer) -> Void {
        { [inlet] in inlet.feed($0) }
    }

    // MARK: - Starting

    func start(
        _ preference: RecognizerPlan.Preference, phrases: [String], onStatus: @escaping @MainActor (String?) -> Void
    ) async throws -> RecognizerPlan.Candidate {
        stop()
        self.phrases = phrases
        restarts = []
        defer { onStatus(nil) }
        let run = run
        let supported = await engines.supported()
        guard run == self.run else { throw CancellationError() }
        candidates = RecognizerPlan.candidates(preference, supported: supported)
        return try await openFirst(of: candidates, onStatus: onStatus)
    }

    /// Runs the first of `list` that starts.
    private func openFirst(
        of list: [RecognizerPlan.Candidate], onStatus: @escaping @MainActor (String?) -> Void
    ) async throws -> RecognizerPlan.Candidate {
        let run = run
        let reservedBefore = await models.reservedNow
        var startsAnyway = true
        for (index, candidate) in list.enumerated() {
            do {
                // The first is worth a second try. After one that hung, no other starts on a doubt.
                let opened = try await open(
                    candidate, tries: index == 0 ? 2 : 1, startsAnyway: startsAnyway, run: run, onStatus: onStatus
                )
                use(opened)
                OCLog.info(.voice, "Recognizer: \(candidate.name, privacy: .public)")
                await models.reserve(candidate.locale, for: .pocketMode)
                await models.releaseLeftovers(notIn: reservedBefore, running: candidate.locale)
                guard run == self.run else { throw CancellationError() }
                returnLater(to: candidates.prefix { $0 != candidate })
                return candidate
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if error is TookTooLong { startsAnyway = false }
                OCLog.error(.voice, "\(candidate.name, privacy: .public) didn't start: \(error: error)")
            }
        }
        throw RecognizerError.notOnDevice
    }

    /// Opens an engine that hears nothing yet.
    private func open(
        _ candidate: RecognizerPlan.Candidate,
        tries: Int,
        startsAnyway: Bool,
        run: Int,
        onStatus: @escaping @MainActor (String?) -> Void
    ) async throws -> Running {
        var isDoubtful = false
        if candidate.engine != .speechRecognizer {
            isDoubtful = try await models.prepare(candidate, tries: tries, onStatus: onStatus) == .doubtful
            guard !isDoubtful || startsAnyway else { throw SpeechModelMissing() }
        }
        try check(run)
        lastSession += 1
        let id = lastSession
        let events = RecognizerEvents(
            piece: { [weak self] piece in
                guard let self, self.running?.id == id else { return }
                self.onPiece?(piece)
            },
            ended: { [weak self] in
                guard let self, self.running?.id == id else { return }
                self.reopen(candidate)
            },
            nextTask: { [weak self] in
                guard let self else { return 0 }
                self.lastTask += 1
                return self.lastTask
            }
        )
        let session = try await opened(candidate, events: events, limit: isDoubtful ? Self.doubtfulStart : nil)
        // Stopped while a model was loading.
        guard run == self.run, !Task.isCancelled else {
            session.stop()
            throw CancellationError()
        }
        if isDoubtful {
            OCLog.info(.voice, "\(candidate.name, privacy: .public) started, though iOS calls its model missing")
        }
        return Running(id: id, candidate: candidate, session: session, isDoubtful: isDoubtful)
    }

    private func check(_ run: Int) throws {
        guard run == self.run, !Task.isCancelled else { throw CancellationError() }
    }

    /// Waits for the engine, at most `limit`. One that comes later is stopped.
    private func opened(
        _ candidate: RecognizerPlan.Candidate, events: RecognizerEvents, limit: Duration?
    ) async throws -> any RecognizerSession {
        let opening = Task { [engines, phrases, inlet] in
            try await engines.open(candidate, phrases: phrases, inlet: inlet, events: events)
        }
        guard let limit else { return try await opening.value }
        let clock = clock
        let isInTime = await withCheckedContinuation { continuation in
            let first = FirstAnswer(continuation)
            let timer = Task {
                try? await clock.sleep(for: limit)
                first.give(false)
            }
            Task {
                _ = await opening.result
                first.give(true)
                timer.cancel()
            }
        }
        guard isInTime else {
            opening.cancel()
            Task { (try? await opening.value)?.stop() }
            throw TookTooLong()
        }
        return try await opening.value
    }

    /// Gives the microphone's audio to an engine, in place of the one before it.
    private func use(_ new: Running) {
        let old = running
        running = new
        new.session.connect()
        old?.session.stop()
    }

    // MARK: - While it runs

    func finalize() {
        running?.session.finalize()
    }

    func startUtterance() -> UtteranceStart {
        let task = running?.session.startUtterance()
        return UtteranceStart(position: inlet.position, task: task)
    }

    func stop() {
        run += 1
        returning?.cancel()
        returning = nil
        inlet.connect(nil)
        running?.session.stop()
        running = nil
    }

    private func reopen(_ candidate: RecognizerPlan.Candidate) {
        running?.session.stop()
        running = nil
        let now = Date()
        restarts = restarts.filter { now.timeIntervalSince($0) < Self.restartWindow } + [now]
        guard restarts.count <= Self.restartLimit else {
            OCLog.error(.voice, "The recognizer keeps stopping")
            stop()
            onFailure?()
            return
        }
        OCLog.info(.voice, "The recognizer ended: starting it again")
        change(to: [candidate] + candidates.filter { $0 != candidate })
    }

    /// An engine whose model iOS called missing can start and still hear nothing.
    func speechWentUnheard() {
        guard let running, running.isDoubtful else { return }
        OCLog.error(.voice, "\(running.candidate.name, privacy: .public) hears nothing: trying the next recognizer")
        let next = candidates.drop { $0 != running.candidate }.dropFirst()
        change(to: Array(next))
    }

    private func change(to list: [RecognizerPlan.Candidate]) {
        let run = run
        Task {
            do {
                let candidate = try await openFirst(of: list, onStatus: { _ in })
                onChange?(candidate)
            } catch is CancellationError {
                // Pocket mode stopped meanwhile.
            } catch {
                guard run == self.run else { return }
                OCLog.error(.voice, "The recognizer didn't start again: \(error: error)")
                onFailure?()
            }
        }
    }

    // MARK: - Back to a better one

    /// Tries the engines that should have run, best first, and changes over in a quiet moment.
    private func returnLater(to better: ArraySlice<RecognizerPlan.Candidate>) {
        returning?.cancel()
        returning = nil
        guard !better.isEmpty else { return }
        let run = run
        returning = Task { [weak self, clock] in
            for wait in Self.returnWaits {
                try? await clock.sleep(for: wait)
                for candidate in better {
                    guard !Task.isCancelled, let self, await self.untilQuiet() else { return }
                    if await self.goBack(to: candidate, run: run) { return }
                }
            }
        }
    }

    private func goBack(to candidate: RecognizerPlan.Candidate, run: Int) async -> Bool {
        do {
            // Never on a doubt: the engine that runs does hear.
            let opened = try await open(candidate, tries: 1, startsAnyway: false, run: run, onStatus: { _ in })
            guard await untilQuiet(), run == self.run else {
                opened.session.stop()
                return true
            }
            use(opened)
            OCLog.info(.voice, "Back to a better recognizer: \(candidate.name, privacy: .public)")
            onChange?(candidate)
            await models.reserve(candidate.locale, for: .pocketMode)
            return true
        } catch {
            OCLog.info(.voice, "\(candidate.name, privacy: .public) still doesn't start: \(error: error)")
            return error is CancellationError
        }
    }

    /// False when it stopped meanwhile.
    private func untilQuiet() async -> Bool {
        while !Task.isCancelled {
            if isQuiet() { return true }
            try? await clock.sleep(for: Self.quietCheck)
        }
        return false
    }
}

/// Resumes once, with whichever answer comes first.
@MainActor
private final class FirstAnswer {
    private var continuation: CheckedContinuation<Bool, Never>?

    init(_ continuation: CheckedContinuation<Bool, Never>) {
        self.continuation = continuation
    }

    func give(_ answer: Bool) {
        continuation?.resume(returning: answer)
        continuation = nil
    }
}
