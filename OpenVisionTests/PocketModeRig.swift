// OpenVision OC - PocketModeRig.swift
// A PocketModeController with a scripted gateway and a microphone, recognizer and voice the tests
// control (docs/fork/PLAN.md section 12, layer 2). Time is GatewayRig's clock, so nothing sleeps.

import AVFoundation
import Combine
import OVCore
import XCTest
@testable import OpenVision

@MainActor
final class FakeRecognizer: PocketRecognizer {
    var onPiece: (@MainActor (UtteranceTranscript.Piece) -> Void)?
    var onFailure: (@MainActor () -> Void)?
    var feed: @Sendable (AVAudioPCMBuffer) -> Void { { _ in } }
    var onChange: (@MainActor (RecognizerPlan.Candidate) -> Void)?
    var isQuiet: @MainActor () -> Bool = { false }
    /// SFSpeechRecognizer's way: a new task for each utterance, whose text can start over.
    var hasTasks = false
    private(set) var task = 0
    private(set) var unheard = 0

    var now: @MainActor () -> Duration = { .zero }
    var error: (any Error)?
    private(set) var phrases: [String] = []
    private(set) var isRunning = false
    private(set) var finalizations = 0
    private(set) var utterances = 0

    func start(
        _ preference: RecognizerPlan.Preference, phrases: [String], onStatus: @escaping @MainActor (String?) -> Void
    ) async throws -> RecognizerPlan.Candidate {
        if let error { throw error }
        self.phrases = phrases
        isRunning = true
        return .init(engine: preference == .dictation ? .dictationTranscriber : .speechTranscriber, locale: "en_IN")
    }

    func finalize() {
        finalizations += 1
        if hasTasks { task += 1 }
    }
    func startUtterance() -> UtteranceStart {
        utterances += 1
        if hasTasks { task += 1 }
        return UtteranceStart(position: now(), task: hasTasks ? task : nil)
    }
    func speechWentUnheard() { unheard += 1 }
    func stop() { isRunning = false }
}

@MainActor
final class FakeAudio: PocketAudio {
    var isVoiceProcessingOn = true
    var otherAudio: String? = "advanced ducking on, minimum level"
    var inputName = "Test glasses"
    var usesGlasses = true
    var isPrivate = true
    var detectsSpeech = true
    var events = PocketAudioEvents()
    var error: (any Error)?
    private(set) var isRunning = false
    private(set) var played: [Earcon] = []
    /// What the microphone's sound goes to.
    private(set) var feed: (@Sendable (AVAudioPCMBuffer) -> Void)?

    /// Set to hold `start` until `letStart`, as a slow engine does.
    var isSlow = false
    private var held: CheckedContinuation<Void, Never>?
    private var epoch = 0

    func start(feed: @escaping @Sendable (AVAudioPCMBuffer) -> Void) async throws {
        epoch += 1
        let mine = epoch
        if isSlow { await withCheckedContinuation { held = $0 } }
        guard epoch == mine else { throw CancellationError() }
        if let error { throw error }
        self.feed = feed
        isRunning = true
    }
    func letStart() {
        held?.resume()
        held = nil
    }
    var isStarting: Bool { held != nil }
    func pause(playing cue: Earcon?) { stop(playing: cue) }
    func resume(whenDone: @escaping @MainActor (_ isBack: Bool) -> Void) {
        epoch += 1
        let mine = epoch
        Task {
            guard epoch == mine else { return }
            isRunning = error == nil
            whenDone(isRunning)
        }
    }
    func released() async {}
    func stop(playing cue: Earcon?) {
        epoch += 1
        isRunning = false
        if let cue { played.append(cue) }
    }
    func play(_ earcon: Earcon) { played.append(earcon) }
}

@MainActor
final class FakeSpeaker: PocketSpeaker {
    var onStart: (@MainActor (String) -> Void)?
    var onProgress: (@MainActor (SpeechTimeline, Duration) -> Void)?
    var onIdle: (@MainActor () -> Void)?
    var isIdle: Bool { queue.isEmpty }
    private(set) var queue: [String] = []
    private(set) var spoken: [String] = []
    private(set) var stops = 0

    func prepare() {}
    func speak(_ sentence: String) {
        spoken.append(sentence)
        queue.append(sentence)
        if queue.count == 1 { onStart?(sentence) }
    }
    func stop() {
        stops += 1
        guard !queue.isEmpty else { return }
        queue = []
        onIdle?()
    }
    func restart() {}

    /// The sentence being spoken was heard to its end.
    func finishSentence() {
        queue.removeFirst()
        if let next = queue.first { onStart?(next) } else { onIdle?() }
    }

    func finishAll() {
        while !queue.isEmpty { finishSentence() }
    }
}

@MainActor
final class FakeCamera: PocketCamera {
    var problem: GlassesProblem?
    var data = Data()
    /// Set to hold a photo until `letGo`.
    var isSlow = false
    private(set) var asked = 0
    private(set) var cancelled = 0
    private(set) var releases = 0
    private(set) var saved: [Data] = []

    func takePhoto() async throws -> GlassesPhoto {
        asked += 1
        while isSlow {
            do {
                try await Task.sleep(for: .milliseconds(1))
            } catch {
                cancelled += 1
                throw error
            }
        }
        if let problem { throw problem }
        return GlassesPhoto(data: data, path: .standalone, isNewSession: asked == 1, captureToJPEG: .seconds(1))
    }
    func release() async { releases += 1 }
    func save(_ photo: Data) async throws { saved.append(photo) }
}

@MainActor
final class PocketRig {
    let gateway = GatewayRig()
    let recognizer = FakeRecognizer()
    let audio = FakeAudio()
    let speaker = FakeSpeaker()
    let camera = FakeCamera()
    var settings = PocketVoiceSettings()
    var permissionProblem: String?
    let glasses = PassthroughSubject<GlassesReading, Never>()
    let cameOnScreen = PassthroughSubject<Void, Never>()
    var isOnScreen = true
    private(set) var notifications = 0
    private(set) var stops = 0
    private(set) var questions: [String] = []
    private(set) var answers: [String] = []
    private(set) var pocketMode: PocketModeController!
    private var phraseStart = Duration.zero

    var now: Duration { gateway.clock.now.offset }

    init() {
        let clock = gateway.clock
        recognizer.now = { clock.now.offset }
        pocketMode = PocketModeController(PocketEnvironment(
            gateway: gateway.service,
            recognizer: recognizer,
            audio: audio,
            speaker: speaker,
            clock: clock,
            now: { clock.now.offset },
            settings: { [unowned self] in self.settings },
            permissionProblem: { [unowned self] in self.permissionProblem },
            history: GatewayChat.History(
                addQuestion: { [unowned self] in self.questions.append($0) },
                addReply: { [unowned self] in self.answers.append($0) }
            ),
            camera: camera,
            surroundings: PocketSurroundings(
                glasses: glasses.eraseToAnyPublisher(),
                isOnScreen: { [unowned self] in self.isOnScreen },
                cameOnScreen: cameOnScreen.eraseToAnyPublisher(),
                postResumeNotification: { [unowned self] in self.notifications += 1 },
                clearResumeNotification: { [unowned self] in self.notifications = 0 },
                didStop: { [unowned self] in self.stops += 1 }
            )
        ))
    }

    func tearDown() {
        pocketMode.stop(.button)
        gateway.tearDown()
    }

    /// Paired, connected and armed.
    func armed() async throws -> ScriptedSocket {
        let socket = try await gateway.connected()
        pocketMode.start()
        await gateway.eventually("armed") { pocketMode.state == .armed }
        return socket
    }

    /// Moves the clock in small steps, so that each timer runs in its turn.
    func pass(_ duration: Duration) async {
        var left = duration
        while left > .zero {
            let step = min(left, .milliseconds(50))
            await settle()
            gateway.clock.advance(by: step)
            await settle()
            left -= step
        }
    }

    /// Lets the main actor's waiting tasks run.
    func settle() async {
        for _ in 0..<12 {
            await Task.yield()
        }
        try? await Task.sleep(for: .milliseconds(1))
    }

    /// The recognizer's text for the phrase being said, revised as it grows.
    func hear(_ text: String, final: Bool = false) {
        recognizer.onPiece?(.init(text: text, start: phraseStart, end: now, isFinal: final))
        if final { phraseStart = now }
    }

    /// Says `text` in one breath and waits until the app takes it as finished.
    func say(_ text: String) async {
        phraseStart = now
        audio.events.speechStarted()
        await pass(.milliseconds(500))
        hear(text)
        await pass(.milliseconds(300))
        audio.events.speechEnded()
        hear(text, final: true)
        await pass(.milliseconds(500))
    }

    /// Asks, and answers its chat.send. Returns the run's id.
    func ask(_ text: String, on socket: ScriptedSocket) async throws -> String {
        await say(text)
        let request = try await socket.nextRequest()
        gateway.accept(request, on: socket)
        await settle()
        return request.params["idempotencyKey"]?.string ?? ""
    }

    func eventually(_ what: String, _ isTrue: () -> Bool) async {
        await gateway.eventually(what, isTrue)
    }
}
