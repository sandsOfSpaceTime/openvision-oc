// OpenVision OC - RecognizerSessions.swift
// The two kinds of engine behind OnDeviceRecognizer (docs/fork/PLAN.md section 7): SpeechAnalyzer with
// SpeechTranscriber or DictationTranscriber, and SFSpeechRecognizer with requiresOnDeviceRecognition.
// The analyzer's set-up follows upstream's meeting notes
// (OpenVision/Services/Meetings/MeetingTranscriber.swift).

import AVFoundation
import CoreMedia
import OVCore
import Speech

/// One engine. It hears nothing until `connect`.
@MainActor
protocol RecognizerSession: AnyObject, Sendable {
    /// Takes the microphone's audio from here on.
    func connect()
    /// Asks for the final text of what was said so far.
    func finalize()
    /// What was said so far doesn't matter any more. Returns the task that hears what comes next, when
    /// that is a new one.
    func startUtterance() -> Int?
    func stop()
}

struct RecognizerEvents {
    var piece: @MainActor (UtteranceTranscript.Piece) -> Void
    /// The engine ended without being stopped.
    var ended: @MainActor () -> Void
    /// A number for a new recognition task, higher than every one before it.
    var nextTask: @MainActor () -> Int
}

/// Makes engines. The tests replace it.
@MainActor
protocol RecognizerEngines {
    /// The engines this phone has, with the locales each can recognise without a server.
    func supported() async -> [RecognizerPlan.Engine: [String]]
    func open(
        _ candidate: RecognizerPlan.Candidate, phrases: [String], inlet: AudioInlet, events: RecognizerEvents
    ) async throws -> any RecognizerSession
}

struct LiveRecognizerEngines: RecognizerEngines {
    func supported() async -> [RecognizerPlan.Engine: [String]] {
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

    func open(
        _ candidate: RecognizerPlan.Candidate, phrases: [String], inlet: AudioInlet, events: RecognizerEvents
    ) async throws -> any RecognizerSession {
        switch candidate.engine {
        case .speechTranscriber, .dictationTranscriber:
            return try await AnalyzerSession.make(candidate, phrases: phrases, inlet: inlet, events: events)
        case .speechRecognizer:
            return DeviceSpeechSession(
                tasks: try AppleSpeechTasks(candidate), phrases: phrases, inlet: inlet, events: events
            )
        }
    }
}

/// Passes the microphone's audio to the running engine, and counts it.
final class AudioInlet: @unchecked Sendable {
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

// MARK: - SpeechAnalyzer

@MainActor
private final class AnalyzerSession: RecognizerSession {
    private let analyzer: SpeechAnalyzer
    private let transcriber: PocketTranscriber
    private let format: AVAudioFormat
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private let inlet: AudioInlet
    private let events: RecognizerEvents
    private let task: Int
    private var results: Task<Void, Never>?

    private init(
        analyzer: SpeechAnalyzer,
        transcriber: PocketTranscriber,
        format: AVAudioFormat,
        input: AsyncStream<AnalyzerInput>.Continuation,
        inlet: AudioInlet,
        events: RecognizerEvents
    ) {
        self.analyzer = analyzer
        self.transcriber = transcriber
        self.format = format
        self.input = input
        self.inlet = inlet
        self.events = events
        task = events.nextTask()
    }

    static func make(
        _ candidate: RecognizerPlan.Candidate, phrases: [String], inlet: AudioInlet, events: RecognizerEvents
    ) async throws -> AnalyzerSession {
        let transcriber = try await PocketTranscriber.make(for: candidate)
        let module = transcriber.module
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else {
            throw SpeechModelMissing()
        }
        let analyzer = SpeechAnalyzer(modules: [module])
        let context = AnalysisContext()
        context.contextualStrings = [.general: phrases]
        try await analyzer.setContext(context)
        try await analyzer.prepareToAnalyze(in: format)
        let (stream, input) = AsyncStream.makeStream(of: AnalyzerInput.self)
        try await analyzer.start(inputSequence: stream)
        return AnalyzerSession(
            analyzer: analyzer, transcriber: transcriber, format: format, input: input, inlet: inlet, events: events
        )
    }

    func connect() {
        let converter = BufferConverter(to: format)
        // The analyzer's time starts at zero with its first buffer.
        let offset = inlet.connect { [input] buffer in
            if let converted = converter.convert(buffer) {
                input.yield(AnalyzerInput(buffer: converted))
            }
        }
        read(offset: offset)
    }

    private func read(offset: Duration) {
        let transcriber = transcriber
        let events = events
        results = Task { [weak self] in
            do {
                switch transcriber {
                case .speech(let speech):
                    for try await result in speech.results {
                        self?.report(result.text, result.range, isFinal: result.isFinal, offset: offset)
                    }
                case .dictation(let dictation):
                    for try await result in dictation.results {
                        self?.report(result.text, result.range, isFinal: result.isFinal, offset: offset)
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

    private func report(_ text: AttributedString, _ range: CMTimeRange, isFinal: Bool, offset: Duration) {
        let now = inlet.position
        func place(_ time: CMTime) -> Duration {
            time.isNumeric ? offset + .seconds(time.seconds) : now
        }
        events.piece(UtteranceTranscript.Piece(
            text: String(text.characters),
            start: place(range.start),
            end: place(range.end),
            isFinal: isFinal,
            task: task
        ))
    }

    func finalize() {
        Task { [analyzer] in
            // Up to the last audio it has taken.
            try? await analyzer.finalize(through: nil)
        }
    }

    /// Its phrases say where they are in the audio, so they need no new task.
    func startUtterance() -> Int? { nil }

    func stop() {
        results?.cancel()
        input.finish()
        Task { [analyzer] in
            await analyzer.cancelAndFinishNow()
        }
    }
}

// MARK: - SFSpeechRecognizer

/// What a recognition task reports.
struct SpeechTaskResult: Sendable {
    var text: String?
    var isFinal = false
    var hasFailed = false
}

/// One recognition task.
protocol SpeechTask: Sendable {
    /// On any thread.
    func append(_ buffer: AVAudioPCMBuffer)
    func endAudio()
    func cancel()
}

/// Starts recognition tasks. The tests replace it.
@MainActor
protocol SpeechTasks {
    /// `onResult` never runs before this returns.
    func begin(vocabulary: [String], onResult: @escaping @MainActor (SpeechTaskResult) -> Void) -> any SpeechTask
}

/// SFSpeechRecognizer, never with Apple's servers.
@MainActor
private struct AppleSpeechTasks: SpeechTasks {
    private struct NotOnDevice: LocalizedError {
        var errorDescription: String? { "On-device recognition isn't available." }
    }

    private final class Running: SpeechTask, @unchecked Sendable {
        let request: SFSpeechAudioBufferRecognitionRequest
        let task: SFSpeechRecognitionTask

        init(request: SFSpeechAudioBufferRecognitionRequest, task: SFSpeechRecognitionTask) {
            self.request = request
            self.task = task
        }

        func append(_ buffer: AVAudioPCMBuffer) { request.append(buffer) }
        func endAudio() { request.endAudio() }
        func cancel() { task.cancel() }
    }

    private let recognizer: SFSpeechRecognizer

    init(_ candidate: RecognizerPlan.Candidate) throws {
        guard
            SFSpeechRecognizer.authorizationStatus() == .authorized,
            let recognizer = SFSpeechRecognizer(locale: Locale(identifier: candidate.locale)),
            recognizer.supportsOnDeviceRecognition
        else { throw NotOnDevice() }
        self.recognizer = recognizer
    }

    func begin(vocabulary: [String], onResult: @escaping @MainActor (SpeechTaskResult) -> Void) -> any SpeechTask {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.contextualStrings = vocabulary
        request.addsPunctuation = true
        let task = recognizer.recognitionTask(with: request) { result, error in
            let heard = SpeechTaskResult(
                text: result?.bestTranscription.formattedString,
                isFinal: result?.isFinal ?? false,
                hasFailed: error != nil
            )
            DispatchQueue.main.async {
                MainActor.assumeIsolated { onResult(heard) }
            }
        }
        return Running(request: request, task: task)
    }
}

/// The older recognizer. Each task is one phrase that keeps growing, so
/// `finalize` hands over to a new task and lets the old one finish, and each utterance starts a new one:
/// after a pause a task's text can start over, and then nothing tells old words from new.
@MainActor
final class DeviceSpeechSession: RecognizerSession {
    private struct Phrase {
        let task: any SpeechTask
        let start: Duration
        /// Set when no more audio goes to it.
        var end: Duration?
    }

    /// A task that fails this soon counts as a failure, not as a pause in speech.
    private static let quickFailure = Duration.seconds(1)
    private static let quickFailureLimit = 5

    private let tasks: any SpeechTasks
    private let vocabulary: [String]
    private let inlet: AudioInlet
    private let events: RecognizerEvents
    private var phrases: [Int: Phrase] = [:]
    private var current = 0
    private var quickFailures = 0
    /// No task runs: the last one ended without having heard a sound.
    private var isWaitingForSound = false

    init(tasks: any SpeechTasks, phrases: [String], inlet: AudioInlet, events: RecognizerEvents) {
        self.tasks = tasks
        vocabulary = phrases
        self.inlet = inlet
        self.events = events
    }

    func connect() {
        begin()
    }

    /// Starts a task and gives it the audio. Returns where in the audio that was.
    @discardableResult
    private func begin() -> Duration {
        isWaitingForSound = false
        let id = events.nextTask()
        current = id
        let task = tasks.begin(vocabulary: vocabulary) { [weak self] in self?.heard(id, $0) }
        let start = inlet.connect { task.append($0) }
        phrases[id] = Phrase(task: task, start: start)
        return start
    }

    private func heard(_ id: Int, _ result: SpeechTaskResult) {
        guard let phrase = phrases[id] else { return }
        let text = result.text
        let hasEnded = result.isFinal || result.hasFailed
        let end = phrase.end ?? inlet.position
        if text != nil { quickFailures = 0 }
        if text != nil || hasEnded {
            // A task that fails has nothing more to say: what it said stays, and is final.
            events.piece(.init(
                text: text ?? "", start: phrase.start, end: end, isFinal: hasEnded, task: id, canStartOver: true
            ))
        }
        guard hasEnded else { return }
        phrases[id] = nil
        guard id == current else { return }
        guard end > phrase.start else {
            beginWithSound()
            return
        }
        if result.hasFailed, end - phrase.start < Self.quickFailure {
            quickFailures += 1
        }
        guard quickFailures < Self.quickFailureLimit else {
            events.ended()
            return
        }
        begin()
    }

    /// The microphone can be silent for minutes, as during a call, and iOS ends a task that hears nothing.
    /// The next one starts with the next sound, which itself is lost: a few hundredths of a second.
    private func beginWithSound() {
        isWaitingForSound = true
        inlet.connect { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.isWaitingForSound else { return }
                    self.begin()
                }
            }
        }
    }

    func finalize() {
        let old = current
        // On its own line: `begin` changes `phrases`, and inside an assignment to it Swift stops the app
        // (docs/fork/DECISIONS.md 118).
        let end = begin()
        phrases[old]?.end = end
        phrases[old]?.task.endAudio()
    }

    func startUtterance() -> Int? {
        let old = phrases
        phrases = [:]
        begin()
        old.values.forEach { $0.task.cancel() }
        return current
    }

    func stop() {
        isWaitingForSound = false
        for phrase in phrases.values {
            phrase.task.cancel()
        }
        phrases = [:]
    }
}
