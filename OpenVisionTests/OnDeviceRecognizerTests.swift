// OpenVision OC - OnDeviceRecognizerTests.swift
// Pocket mode's recognizer with a pretend iOS (docs/fork/DECISIONS.md 113): models that iOS calls
// missing though they are there, install errors, the older recognizer standing in and the better one
// coming back, and the reservations shared with meeting notes.

import AVFoundation
import OVCore
import Speech
import XCTest
@testable import OpenVision

@MainActor
private final class FakeAssets: SpeechAssets {
    struct Refused: Error {}
    struct Download: SpeechModelDownload {
        let error: Refused?
        var fraction: Double { 0.5 }
        func run() async throws { if let error { throw error } }
    }
    enum Answer { case nothing, download, failingDownload, error }

    var installed: Set<String> = []
    var answer = Answer.nothing
    var reserved: [String] = []
    var reservationLimit = 5
    private(set) var questions = 0
    private(set) var released: [String] = []

    func status(of candidate: RecognizerPlan.Candidate) async -> AssetInventory.Status {
        installed.contains(candidate.name) ? .installed : .supported
    }
    func installation(of candidate: RecognizerPlan.Candidate) async throws -> (any SpeechModelDownload)? {
        questions += 1
        switch answer {
        case .nothing: return nil
        case .error: throw Refused()
        case .failingDownload: return Download(error: Refused())
        case .download:
            installed.insert(candidate.name)
            return Download(error: nil)
        }
    }
    func reserve(_ locale: String) async throws {
        guard reserved.count < reservationLimit else { throw Refused() }
        reserved.append(locale)
    }
    func release(_ locale: String) async {
        released.append(locale)
        reserved.removeAll { $0 == locale }
    }
}

@MainActor
private final class FakeEngines: RecognizerEngines {
    final class Session: RecognizerSession {
        let events: RecognizerEvents
        private(set) var isConnected = false
        private(set) var isStopped = false
        init(_ events: RecognizerEvents) { self.events = events }
        func connect() { isConnected = true }
        func finalize() {}
        func startUtterance() -> Int? { nil }
        func stop() { isStopped = true }
    }
    struct Broken: Error {}

    /// Engines that don't start.
    var broken: Set<RecognizerPlan.Engine> = []
    /// Holds every start until `letOpen`.
    var isSlow = false
    private var held: [CheckedContinuation<Void, Never>] = []
    var isOpening: Bool { !held.isEmpty }
    func letOpen() {
        isSlow = false
        held.forEach { $0.resume() }
        held = []
    }

    /// Engines whose start never ends.
    var hanging: Set<RecognizerPlan.Engine> = []
    private(set) var sessions: [Session] = []

    func supported() async -> [RecognizerPlan.Engine: [String]] {
        [.speechTranscriber: ["en_IN"], .dictationTranscriber: ["en_IN"], .speechRecognizer: ["en-IN"]]
    }
    func open(
        _ candidate: RecognizerPlan.Candidate, phrases: [String], inlet: AudioInlet, events: RecognizerEvents
    ) async throws -> any RecognizerSession {
        if hanging.contains(candidate.engine) { try await Task.sleep(for: .seconds(3_600)) }
        if broken.contains(candidate.engine) { throw Broken() }
        if isSlow { await withCheckedContinuation { held.append($0) } }
        let session = Session(events)
        sessions.append(session)
        return session
    }
}

/// SFSpeechRecognizer's tasks, answered by the tests.
@MainActor
private final class FakeSpeechTasks: SpeechTasks {
    final class Work: SpeechTask, @unchecked Sendable {
        private let lock = NSLock()
        private var state = (buffers: 0, hasEnded: false, isCancelled: false)
        let onResult: @MainActor (SpeechTaskResult) -> Void

        init(_ onResult: @escaping @MainActor (SpeechTaskResult) -> Void) { self.onResult = onResult }

        var buffers: Int { lock.withLock { state.buffers } }
        var hasEnded: Bool { lock.withLock { state.hasEnded } }
        func append(_ buffer: AVAudioPCMBuffer) { lock.withLock { state.buffers += 1 } }
        func endAudio() { lock.withLock { state.hasEnded = true } }
        func cancel() { lock.withLock { state.isCancelled = true } }
    }

    private(set) var all: [Work] = []

    func begin(vocabulary: [String], onResult: @escaping @MainActor (SpeechTaskResult) -> Void) -> any SpeechTask {
        let work = Work(onResult)
        all.append(work)
        return work
    }
}

/// The older recognizer's session (build 8.5 crashed in it).
@MainActor
final class DeviceSpeechSessionTests: XCTestCase {
    private let tasks = FakeSpeechTasks()
    private let inlet = AudioInlet()
    private var pieces: [UtteranceTranscript.Piece] = []
    private var ends = 0
    private var lastTask = 0
    private var session: DeviceSpeechSession!

    override func setUp() async throws {
        session = DeviceSpeechSession(tasks: tasks, phrases: ["Hey Jarvis"], inlet: inlet, events: RecognizerEvents(
            piece: { [weak self] in self?.pieces.append($0) },
            ended: { [weak self] in self?.ends += 1 },
            nextTask: { [weak self] in
                self?.lastTask += 1
                return self?.lastTask ?? 0
            }
        ))
        session.connect()
    }

    override func tearDown() async throws {
        session.stop()
        session = nil
    }

    private func feed(_ seconds: Double) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        inlet.feed(try XCTUnwrap(AVAudioPCMBuffer.silence(seconds, format: format)))
    }

    func testTheWakePhraseThenItsEndThenTheRequest() async throws {
        try feed(1)
        tasks.all[0].onResult(.init(text: "Hey Jarvis"))
        // Speech ended: build 8.5 crashed here, each time.
        session.finalize()
        XCTAssertEqual(tasks.all.count, 2)
        XCTAssertTrue(tasks.all[0].hasEnded)
        try feed(1)
        XCTAssertEqual(tasks.all[1].buffers, 1, "the new task hears what comes next")
        tasks.all[0].onResult(.init(text: "Hey Jarvis.", isFinal: true))
        tasks.all[1].onResult(.init(text: "What time is it"))
        session.finalize()
        tasks.all[1].onResult(.init(text: "What time is it?", isFinal: true))
        XCTAssertEqual(pieces.map(\.text), ["Hey Jarvis", "Hey Jarvis.", "What time is it", "What time is it?"])
        XCTAssertEqual(pieces.map(\.task), [1, 1, 2, 2])
        XCTAssertEqual(pieces[1].end, .seconds(1), "it ended where the next one began")
        XCTAssertEqual(pieces[3].end, .seconds(2))
        XCTAssertEqual(ends, 0)
    }

    /// With the glasses off the microphone is muted, for up to ten minutes.
    func testWithoutSoundItWaitsInsteadOfGivingUp() async throws {
        for _ in 0..<20 {
            tasks.all.last?.onResult(.init(hasFailed: true))
        }
        XCTAssertEqual(ends, 0)
        try feed(0.1)
        for _ in 0..<20 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(20))
        try feed(0.1)
        XCTAssertEqual(tasks.all.last?.buffers, 1, "it hears again when the sound is back")
        tasks.all.last?.onResult(.init(text: "Hey Jarvis"))
        XCTAssertEqual(pieces.last?.text, "Hey Jarvis")
    }

    func testATaskThatKeepsFailingWithSoundEndsIt() async throws {
        for _ in 0..<5 {
            try feed(0.1)
            tasks.all.last?.onResult(.init(hasFailed: true))
        }
        XCTAssertEqual(ends, 1)
    }
}

@MainActor
final class OnDeviceRecognizerTests: XCTestCase {
    private let assets = FakeAssets()
    private let engines = FakeEngines()
    private let clock = TestClock()
    private var recognizer: OnDeviceRecognizer!
    private var changes: [String] = []
    private var isQuiet = true
    private var started: Result<String, any Error>?

    private static let speech = "SpeechTranscriber en-IN"

    override func setUp() async throws {
        recognizer = OnDeviceRecognizer(
            models: SpeechModels(assets: assets, clock: clock), engines: engines, clock: clock
        )
        recognizer.onChange = { [weak self] in self?.changes.append($0.name) }
        recognizer.isQuiet = { [weak self] in self?.isQuiet ?? false }
    }

    override func tearDown() async throws {
        recognizer.stop()
    }

    /// Starts it, and moves the clock until it has.
    private func start(_ preference: RecognizerPlan.Preference = .automatic) async throws -> String {
        started = nil
        let recognizer = try XCTUnwrap(recognizer)
        Task {
            do {
                started = .success(try await recognizer.start(preference, phrases: [], onStatus: { _ in }).name)
            } catch {
                started = .failure(error)
            }
        }
        await pass(.seconds(20)) { started != nil }
        return try XCTUnwrap(started, "it never started").get()
    }

    private func pass(_ duration: Duration, until isDone: () -> Bool = { false }) async {
        var left = duration
        while left > .zero, !isDone() {
            for _ in 0..<12 { await Task.yield() }
            try? await Task.sleep(for: .milliseconds(1))
            clock.advance(by: .milliseconds(500))
            left -= .milliseconds(500)
        }
        for _ in 0..<12 { await Task.yield() }
    }

    // MARK: Models

    func testAnInstalledModelStartsAtOnce() async throws {
        assets.installed = [Self.speech]
        let name = try await start()
        XCTAssertEqual(name, Self.speech)
        XCTAssertEqual(assets.questions, 0)
        XCTAssertEqual(assets.reserved, ["en_IN"], "so that iOS keeps it")
    }

    func testAModelWronglyCalledMissingStartsAnyway() async throws {
        let name = try await start()
        XCTAssertEqual(name, Self.speech, "build 7.3 gave up here")
        XCTAssertEqual(assets.questions, 2, "asked again, with a new transcriber")
        XCTAssertEqual(engines.sessions.count, 1)
    }

    func testAnErrorIsLoggedAndTheOlderRecognizerStandsIn() async throws {
        assets.answer = .error
        engines.broken = [.speechTranscriber, .dictationTranscriber]
        let name = try await start()
        XCTAssertEqual(name, "SFSpeechRecognizer en-IN")
        OCLog.store.flush()
        let log = OCLog.store.logText()
        XCTAssertTrue(log.contains("Asking for the speech model failed: Refused 1"), "the error's type and code")
        XCTAssertTrue(log.contains("iOS said not installed, then no answer, then not installed"))
    }

    func testADownloadIsWaitedFor() async throws {
        assets.answer = .download
        let name = try await start()
        XCTAssertEqual(name, Self.speech)
        XCTAssertEqual(assets.questions, 1)
    }

    func testAnEngineThatHangsDoesNotHoldUpTheStart() async throws {
        engines.hanging = [.speechTranscriber, .dictationTranscriber]
        let name = try await start()
        XCTAssertEqual(name, "SFSpeechRecognizer en-IN")
    }

    func testTheTestSettingUsesOnlyTheOlderRecognizer() async throws {
        assets.installed = [Self.speech]
        let name = try await start(.older)
        XCTAssertEqual(name, "SFSpeechRecognizer en-IN")
        await pass(.seconds(40))
        XCTAssertEqual(changes, [], "it stays")
    }

    // MARK: Coming back

    func testTheBetterRecognizerComesBackInAQuietMoment() async throws {
        assets.answer = .failingDownload
        engines.broken = [.speechTranscriber, .dictationTranscriber]
        _ = try await start()
        let older = try XCTUnwrap(engines.sessions.last)
        engines.broken = []
        assets.installed = [Self.speech]
        isQuiet = false
        await pass(.seconds(40))
        XCTAssertEqual(changes, [], "somebody is speaking")
        XCTAssertFalse(older.isStopped)
        isQuiet = true
        await pass(.seconds(3)) { !changes.isEmpty }
        XCTAssertEqual(changes, [Self.speech])
        XCTAssertTrue(older.isStopped)
        XCTAssertEqual(engines.sessions.last?.isConnected, true)
    }

    /// Pocket mode pauses, or the glasses come off, while the better one is opening.
    func testABetterRecognizerThatIsOpeningWaitsForAPauseToEnd() async throws {
        assets.answer = .failingDownload
        engines.broken = [.speechTranscriber, .dictationTranscriber]
        _ = try await start()
        let older = try XCTUnwrap(engines.sessions.last)
        engines.broken = []
        engines.isSlow = true
        assets.installed = [Self.speech]
        await pass(.seconds(40)) { engines.isOpening }
        XCTAssertTrue(engines.isOpening)
        isQuiet = false
        engines.letOpen()
        await pass(.seconds(60))
        XCTAssertEqual(changes, [])
        XCTAssertFalse(older.isStopped)
        XCTAssertEqual(engines.sessions.last?.isConnected, false)
        isQuiet = true
        await pass(.seconds(3)) { !changes.isEmpty }
        XCTAssertEqual(changes, [Self.speech])
    }

    func testItNeverComesBackOnADoubt() async throws {
        engines.broken = [.speechTranscriber, .dictationTranscriber]
        _ = try await start()
        engines.broken = []
        await pass(.seconds(40))
        XCTAssertEqual(changes, [])
        recognizer.stop()
        assets.installed = [Self.speech]
        await pass(.seconds(120))
        XCTAssertEqual(changes, [], "stopped")
    }

    func testADoubtfulEngineThatHearsNothingIsReplaced() async throws {
        _ = try await start()
        recognizer.speechWentUnheard()
        await pass(.seconds(10)) { !changes.isEmpty }
        XCTAssertEqual(changes, ["DictationTranscriber en-IN"])
        XCTAssertEqual(engines.sessions.first?.isStopped, true)
    }

    func testAnEngineThatIsSureIsLeftAlone() async throws {
        assets.installed = [Self.speech]
        _ = try await start()
        recognizer.speechWentUnheard()
        await pass(.seconds(3))
        XCTAssertEqual(changes, [])
    }

    func testPiecesOfAnEngineThatWasReplacedAreDropped() async throws {
        var heard = 0
        recognizer.onPiece = { _ in heard += 1 }
        _ = try await start()
        let first = try XCTUnwrap(engines.sessions.first)
        let piece = UtteranceTranscript.Piece(text: "Hey", start: .zero, end: .seconds(1), isFinal: false)
        first.events.piece(piece)
        XCTAssertEqual(heard, 1)
        recognizer.speechWentUnheard()
        await pass(.seconds(10)) { !changes.isEmpty }
        first.events.piece(piece)
        XCTAssertEqual(heard, 1)
    }

    // MARK: Reservations

    func testAtTheLimitPocketModeTakesALanguageNothingUses() async {
        assets.reserved = ["de_DE", "hi_IN"]
        assets.reservationLimit = 2
        let models = SpeechModels(assets: assets, clock: clock) { "de_DE" }
        await models.reserve("en_IN", for: .pocketMode)
        XCTAssertEqual(assets.reserved, ["de_DE", "en_IN"], "the meeting that is running keeps its own")
        XCTAssertEqual(assets.released, ["hi_IN"])
    }

    func testAMeetingNeverTakesPocketModesLanguage() async {
        assets.reserved = ["en_IN"]
        assets.reservationLimit = 1
        let models = SpeechModels(assets: assets, clock: clock)
        await models.reserve("en_IN", for: .pocketMode)
        await models.reserve("de_DE", for: .meetingNotes)
        XCTAssertEqual(assets.reserved, ["en_IN"])
        XCTAssertEqual(assets.released, [])
    }
}
