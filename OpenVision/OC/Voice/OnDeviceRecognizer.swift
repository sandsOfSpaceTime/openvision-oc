// OpenVision OC - OnDeviceRecognizer.swift
// Pocket mode's speech recognition, on the phone only (docs/fork/PLAN.md section 7): SpeechAnalyzer
// with SpeechTranscriber or DictationTranscriber, else SFSpeechRecognizer with
// requiresOnDeviceRecognition, in the order RecognizerPlan gives. With none it throws, and nothing
// listens. The analyzer's set-up, model download and restarts follow upstream's meeting notes
// (OpenVision/Services/Meetings/MeetingTranscriber.swift), whose downloaded models it shares.
//
// The vocabulary list goes to every engine, but Apple documents it only for DictationTranscriber and
// SFSpeechRecognizer: SpeechTranscriber ignores it.

import AVFoundation
import CoreMedia
import OVCore
import Speech

/// What PocketModeController needs from the recognizer.
@MainActor
protocol PocketRecognizer: AnyObject {
    var onPiece: (@MainActor (UtteranceTranscript.Piece) -> Void)? { get set }
    /// It stopped by itself and can't go on.
    var onFailure: (@MainActor () -> Void)? { get set }
    /// Takes the microphone's audio, on any thread.
    var feed: @Sendable (AVAudioPCMBuffer) -> Void { get }
    /// How much audio it has been given.
    var position: Duration { get }

    /// Starts the first engine that runs on this phone, and returns it. `onStatus` says what it waits
    /// for, such as a download. Throws `RecognizerError.notOnDevice` when there's none.
    func start(
        _ preference: RecognizerPlan.Preference, phrases: [String], onStatus: @escaping @MainActor (String?) -> Void
    ) async throws -> RecognizerPlan.Candidate
    /// Asks for the final text of what was said so far.
    func finalize()
    func stop()
}

enum RecognizerError: LocalizedError {
    case notOnDevice

    var errorDescription: String? {
        "This phone can't recognise English speech on the device, so Pocket mode doesn't listen. "
            + "Connect to Wi-Fi once, so iOS can download its speech model, then try again."
    }
}

/// One running engine.
@MainActor
private protocol RecognizerSession: AnyObject {
    func finalize()
    func stop()
}

/// Passes the microphone's audio to the running engine, and counts it.
private final class AudioInlet: @unchecked Sendable {
    private let lock = NSLock()
    private var seconds = 0.0
    private var target: ((AVAudioPCMBuffer) -> Void)?

    var position: Duration {
        lock.withLock { .seconds(seconds) }
    }

    /// Returns how much audio came before `target` took over.
    @discardableResult
    func connect(_ target: ((AVAudioPCMBuffer) -> Void)?) -> Duration {
        lock.withLock {
            self.target = target
            return .seconds(seconds)
        }
    }

    func feed(_ buffer: AVAudioPCMBuffer) {
        lock.withLock {
            seconds += Double(buffer.frameLength) / max(buffer.format.sampleRate, 1)
            target?(buffer)
        }
    }
}

@MainActor
final class OnDeviceRecognizer: PocketRecognizer {
    /// An engine that ends by itself is started again, up to this often in `restartWindow` seconds.
    private static let restartLimit = 5
    private static let restartWindow = 600.0

    var onPiece: (@MainActor (UtteranceTranscript.Piece) -> Void)?
    var onFailure: (@MainActor () -> Void)?

    private let inlet = AudioInlet()
    private var session: (any RecognizerSession)?
    private var phrases: [String] = []
    private var restarts: [Date] = []
    /// Goes up with every start and stop, so late results of an old session are dropped.
    private var generation = 0

    var feed: @Sendable (AVAudioPCMBuffer) -> Void {
        { [inlet] in inlet.feed($0) }
    }

    var position: Duration { inlet.position }

    func start(
        _ preference: RecognizerPlan.Preference, phrases: [String], onStatus: @escaping @MainActor (String?) -> Void
    ) async throws -> RecognizerPlan.Candidate {
        stop()
        self.phrases = phrases
        restarts = []
        defer { onStatus(nil) }
        for candidate in RecognizerPlan.candidates(preference, supported: await Self.supported()) {
            do {
                try await open(candidate, onStatus: onStatus)
                OCLog.info(.voice, "Recognizer: \(candidate.name, privacy: .public)")
                return candidate
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                OCLog.error(.voice, "\(candidate.name, privacy: .public) didn't start: \(error: error)")
            }
        }
        OCLog.error(.voice, "No recognizer runs on this phone")
        throw RecognizerError.notOnDevice
    }

    func finalize() {
        session?.finalize()
    }

    func stop() {
        generation += 1
        inlet.connect(nil)
        session?.stop()
        session = nil
    }

    /// The engines this phone has, with the locales each can recognise without a server.
    private static func supported() async -> [RecognizerPlan.Engine: [String]] {
        var supported: [RecognizerPlan.Engine: [String]] = [:]
        if SpeechTranscriber.isAvailable {
            supported[.speechTranscriber] = await SpeechTranscriber.supportedLocales.map(\.identifier)
        }
        supported[.dictationTranscriber] = await DictationTranscriber.supportedLocales.map(\.identifier)
        supported[.speechRecognizer] = RecognizerPlan.locales.filter {
            SFSpeechRecognizer(locale: Locale(identifier: $0))?.supportsOnDeviceRecognition == true
        }
        return supported
    }

    private func open(
        _ candidate: RecognizerPlan.Candidate, onStatus: @escaping @MainActor (String?) -> Void
    ) async throws {
        generation += 1
        let generation = generation
        let events = SessionEvents(
            piece: { [weak self] piece in
                guard let self, self.generation == generation else { return }
                self.onPiece?(piece)
            },
            ended: { [weak self] in
                guard let self, self.generation == generation else { return }
                self.reopen(candidate)
            }
        )
        let session: any RecognizerSession
        switch candidate.engine {
        case .speechTranscriber, .dictationTranscriber:
            session = try await AnalyzerSession.make(
                candidate, phrases: phrases, inlet: inlet, events: events, onStatus: onStatus
            )
        case .speechRecognizer:
            session = try DeviceSpeechSession(candidate, phrases: phrases, inlet: inlet, events: events)
        }
        // Stopped while a model was loading.
        guard self.generation == generation, !Task.isCancelled else {
            session.stop()
            throw CancellationError()
        }
        self.session = session
    }

    private func reopen(_ candidate: RecognizerPlan.Candidate) {
        session?.stop()
        session = nil
        let now = Date()
        restarts = restarts.filter { now.timeIntervalSince($0) < Self.restartWindow } + [now]
        guard restarts.count <= Self.restartLimit else {
            OCLog.error(.voice, "The recognizer keeps stopping")
            stop()
            onFailure?()
            return
        }
        OCLog.info(.voice, "The recognizer ended: starting it again")
        Task {
            do {
                try await open(candidate, onStatus: { _ in })
            } catch is CancellationError {
                // Pocket mode stopped meanwhile.
            } catch {
                OCLog.error(.voice, "The recognizer didn't start again: \(error: error)")
                onFailure?()
            }
        }
    }
}

private struct SessionEvents {
    var piece: @MainActor (UtteranceTranscript.Piece) -> Void
    /// The engine ended without being stopped.
    var ended: @MainActor () -> Void
}

// MARK: - SpeechAnalyzer

@MainActor
private final class AnalyzerSession: RecognizerSession {
    private enum Transcriber {
        case speech(SpeechTranscriber)
        case dictation(DictationTranscriber)

        var module: any SpeechModule {
            switch self {
            case .speech(let transcriber): return transcriber
            case .dictation(let transcriber): return transcriber
            }
        }
    }

    private struct Unsupported: LocalizedError {
        var errorDescription: String? { "The speech model isn't available." }
    }

    private let analyzer: SpeechAnalyzer
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private let inlet: AudioInlet
    private var results: Task<Void, Never>?

    private init(
        analyzer: SpeechAnalyzer, input: AsyncStream<AnalyzerInput>.Continuation, inlet: AudioInlet
    ) {
        self.analyzer = analyzer
        self.input = input
        self.inlet = inlet
    }

    static func make(
        _ candidate: RecognizerPlan.Candidate,
        phrases: [String],
        inlet: AudioInlet,
        events: SessionEvents,
        onStatus: @escaping @MainActor (String?) -> Void
    ) async throws -> AnalyzerSession {
        let transcriber = try await transcriber(for: candidate)
        let module = transcriber.module
        try await install(module, locale: Locale(identifier: candidate.locale), onStatus: onStatus)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else {
            throw Unsupported()
        }
        let analyzer = SpeechAnalyzer(modules: [module])
        let context = AnalysisContext()
        context.contextualStrings = [.general: phrases]
        try await analyzer.setContext(context)
        try await analyzer.prepareToAnalyze(in: format)
        let (stream, input) = AsyncStream.makeStream(of: AnalyzerInput.self)
        try await analyzer.start(inputSequence: stream)

        let session = AnalyzerSession(analyzer: analyzer, input: input, inlet: inlet)
        let converter = BufferConverter(to: format)
        // The analyzer's time starts at zero with its first buffer.
        let offset = inlet.connect { buffer in
            if let converted = converter.convert(buffer) {
                input.yield(AnalyzerInput(buffer: converted))
            }
        }
        session.read(transcriber, offset: offset, events: events)
        return session
    }

    private static func transcriber(for candidate: RecognizerPlan.Candidate) async throws -> Transcriber {
        let wanted = Locale(identifier: candidate.locale)
        if candidate.engine == .speechTranscriber {
            guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) else { throw Unsupported() }
            return .speech(SpeechTranscriber(
                locale: locale,
                transcriptionOptions: [],
                reportingOptions: [.volatileResults, .fastResults],
                attributeOptions: []
            ))
        }
        guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: wanted) else {
            throw Unsupported()
        }
        return .dictation(DictationTranscriber(
            locale: locale,
            contentHints: [],
            transcriptionOptions: [.punctuation],
            reportingOptions: [.volatileResults],
            attributeOptions: []
        ))
    }

    /// Downloads the model if this phone doesn't have it. Stopping returns at once: the download goes
    /// on by itself, for next time.
    private static func install(
        _ module: any SpeechModule, locale: Locale, onStatus: @escaping @MainActor (String?) -> Void
    ) async throws {
        switch await AssetInventory.status(forModules: [module]) {
        case .installed: return
        case .supported, .downloading: break
        default: throw Unsupported()
        }
        OCLog.info(.voice, "Downloading the speech model")
        onStatus("Downloading the speech model (one time)…")
        let progress = DownloadProgress()
        Task.detached {
            do {
                _ = try? await AssetInventory.reserve(locale: locale)
                if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
                    progress.follow(request.progress)
                    try await request.downloadAndInstall()
                }
                progress.end()
            } catch {
                progress.end()
            }
        }
        while !progress.isDone {
            try await Task.sleep(for: .milliseconds(300))
            if let fraction = progress.fraction {
                onStatus("Downloading the speech model (one time)… \(Int(fraction * 100))%")
            }
        }
        onStatus(nil)
        guard await AssetInventory.status(forModules: [module]) == .installed else { throw Unsupported() }
    }

    private func read(_ transcriber: Transcriber, offset: Duration, events: SessionEvents) {
        results = Task { [weak self] in
            do {
                switch transcriber {
                case .speech(let speech):
                    for try await result in speech.results {
                        self?.report(result.text, result.range, isFinal: result.isFinal, offset: offset, events: events)
                    }
                case .dictation(let dictation):
                    for try await result in dictation.results {
                        self?.report(result.text, result.range, isFinal: result.isFinal, offset: offset, events: events)
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                OCLog.error(.voice, "Speech analysis failed: \(error: error)")
            }
            guard !Task.isCancelled else { return }
            events.ended()
        }
    }

    private func report(
        _ text: AttributedString, _ range: CMTimeRange, isFinal: Bool, offset: Duration, events: SessionEvents
    ) {
        let now = inlet.position
        func place(_ time: CMTime) -> Duration {
            time.isNumeric ? offset + .seconds(time.seconds) : now
        }
        events.piece(UtteranceTranscript.Piece(
            text: String(text.characters), start: place(range.start), end: place(range.end), isFinal: isFinal
        ))
    }

    func finalize() {
        Task { [analyzer] in
            // Up to the last audio it has taken.
            try? await analyzer.finalize(through: nil)
        }
    }

    func stop() {
        results?.cancel()
        input.finish()
        Task { [analyzer] in
            await analyzer.cancelAndFinishNow()
        }
    }
}

/// A model download, followed from another task.
private final class DownloadProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var progress: Progress?
    private var hasEnded = false

    var isDone: Bool { lock.withLock { hasEnded } }
    var fraction: Double? { lock.withLock { progress?.fractionCompleted } }

    func follow(_ progress: Progress) {
        lock.withLock { self.progress = progress }
    }

    func end() {
        lock.withLock { hasEnded = true }
    }
}

// MARK: - SFSpeechRecognizer

/// The older recognizer, never with Apple's servers. Each task is one phrase that keeps growing, so
/// `finalize` hands over to a new task and lets the old one finish.
@MainActor
private final class DeviceSpeechSession: RecognizerSession {
    private struct NotOnDevice: LocalizedError {
        var errorDescription: String? { "On-device recognition isn't available." }
    }

    private struct Phrase {
        let request: SFSpeechAudioBufferRecognitionRequest
        let task: SFSpeechRecognitionTask
        let start: Duration
        /// Set when no more audio goes to it.
        var end: Duration?
    }

    /// A task that fails this soon counts as a failure, not as a pause in speech.
    private static let quickFailure = Duration.seconds(1)
    private static let quickFailureLimit = 5

    private let recognizer: SFSpeechRecognizer
    private let vocabulary: [String]
    private let inlet: AudioInlet
    private let events: SessionEvents
    private var phrases: [Int: Phrase] = [:]
    private var current = 0
    private var quickFailures = 0

    init(
        _ candidate: RecognizerPlan.Candidate, phrases: [String], inlet: AudioInlet, events: SessionEvents
    ) throws {
        guard
            SFSpeechRecognizer.authorizationStatus() == .authorized,
            let recognizer = SFSpeechRecognizer(locale: Locale(identifier: candidate.locale)),
            recognizer.supportsOnDeviceRecognition
        else { throw NotOnDevice() }
        self.recognizer = recognizer
        vocabulary = phrases
        self.inlet = inlet
        self.events = events
        begin()
    }

    private func begin() {
        current += 1
        let id = current
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.contextualStrings = vocabulary
        request.addsPunctuation = true
        let start = inlet.connect { request.append($0) }
        let task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let hasFailed = error != nil
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.heard(id, text, isFinal: isFinal, hasFailed: hasFailed) }
            }
        }
        phrases[id] = Phrase(request: request, task: task, start: start)
    }

    private func heard(_ id: Int, _ text: String?, isFinal: Bool, hasFailed: Bool) {
        guard let phrase = phrases[id] else { return }
        let end = phrase.end ?? inlet.position
        if let text {
            quickFailures = 0
            events.piece(.init(text: text, start: phrase.start, end: end, isFinal: isFinal))
        }
        guard isFinal || hasFailed else { return }
        phrases[id] = nil
        guard id == current else { return }
        if hasFailed, end - phrase.start < Self.quickFailure {
            quickFailures += 1
        }
        guard quickFailures < Self.quickFailureLimit else {
            events.ended()
            return
        }
        begin()
    }

    func finalize() {
        let old = current
        begin()
        phrases[old]?.end = inlet.position
        phrases[old]?.request.endAudio()
    }

    func stop() {
        for phrase in phrases.values {
            phrase.task.cancel()
        }
        phrases = [:]
    }
}
