// OpenVision OC - VoiceAudioTests.swift
// Pocket mode's audio engine without a microphone (docs/fork/DECISIONS.md 106 and 107): an engine that
// deadlocked build 6.4, notifications that must not restart it, route changes, and voice processing.

import AVFoundation
import OVCore
import XCTest
@testable import OpenVision

/// Behaves like AVAudioEngine did in build 6.4's crash reports: it posts its configuration change from
/// its own queue, waiting for every observer, and its end waits for that queue.
private final class FakeEngine: VoiceEngineUnit, @unchecked Sendable {
    final class Source: NSObject {}

    let queue = DispatchQueue(label: "engine")
    let source = Source()
    let lab: EngineLab
    let isVoiceProcessingOn: Bool

    var notifier: AnyObject { source }
    var isRunning: Bool { lab.isRunning(self) }
    var hasCurrentFormat: Bool { true }
    var summary: String { "a test engine" }
    var otherAudio: String? { isVoiceProcessingOn ? "ducks a little" : nil }

    init(lab: EngineLab, voiceProcessing: Bool) {
        self.lab = lab
        isVoiceProcessingOn = voiceProcessing
    }

    deinit {
        lab.ended(onMain: Thread.isMainThread)
        queue.sync {}
    }

    /// Posts on the engine's queue, and waits there for the observers.
    func postChange() {
        let source = source
        queue.async { NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: source) }
    }

    func startAgain() throws { try lab.startAgain(self) }
    func play(_ buffer: AVAudioPCMBuffer, on player: VoicePlayer, whenDone: @escaping @Sendable (PlayOutcome) -> Void) {
        whenDone(.played)
    }
    func stopSpeech() {}
    func stop() { lab.stopped(self) }
}

/// Makes the fake engines and counts what is done to them, from any thread.
private final class EngineLab: @unchecked Sendable {
    private let lock = NSLock()
    private var running: ObjectIdentifier?
    private weak var latest: FakeEngine?
    private var state = Counts()

    struct Counts {
        var builds: [Bool] = []
        var startsAgain = 0
        var ends = 0
        var endsOnMain = 0
        var workOnMain = 0
        var activations = 0
        var deactivations = 0
        var devices = AudioRestartPolicy.Devices(input: "phone", output: "speaker")
        /// Starts with voice processing that fail.
        var refusals = 0
        var refusesAll = false
        var isHandsFree = false
        var isPrivate = false
        /// Starts with voice processing on the glasses that throw the route onto the phone for a moment
        /// and stop the engine, as iOS did in build 8.5.
        var flickers = 0
        /// Moments (of 100 ms) until the glasses' microphone can be opened.
        var notReady = 0
        var postsChangeAtStart = false
        var usesUpstreamOptions: Bool?
    }

    /// Starts with voice processing that fail for a reason of their own.
    private struct Refused: Error {}

    private static let glasses = AudioRestartPolicy.Devices(input: "glasses", output: "glasses")
    private static let phone = AudioRestartPolicy.Devices(input: "phone", output: "speaker")
    /// Moments the route has been away from the glasses.
    private var away: Int?

    func moveToGlasses() {
        set {
            $0.devices = Self.glasses
            $0.isHandsFree = true
        }
    }

    /// 100 ms pass. True when the route changed.
    func tick() -> Bool {
        lock.withLock {
            state.notReady = max(0, state.notReady - 1)
            guard let moments = away else { return false }
            away = moments + 1
            if moments == 3 {
                state.devices = Self.glasses
                state.isHandsFree = true
                away = nil
            }
            return moments == 0 || moments == 3
        }
    }

    /// Only with the lock.
    private func flicker() {
        guard state.isHandsFree, state.flickers > 0 else { return }
        state.flickers -= 1
        state.devices = Self.phone
        state.isHandsFree = false
        running = nil
        away = 0
    }

    var counts: Counts { lock.withLock { state } }
    var engine: FakeEngine? { lock.withLock { latest } }

    func set(_ change: (inout Counts) -> Void) { lock.withLock { change(&state) } }

    func make(voiceProcessing: Bool) throws -> FakeEngine {
        let engine = FakeEngine(lab: self, voiceProcessing: voiceProcessing)
        try lock.withLock {
            state.builds.append(voiceProcessing)
            if Thread.isMainThread { state.workOnMain += 1 }
            if state.refusesAll { throw VoiceAudioError.noMicrophone }
            if state.isHandsFree, state.notReady > 0 { throw VoiceAudioError.noMicrophone }
            if voiceProcessing, state.refusals > 0 {
                state.refusals -= 1
                throw Refused()
            }
            running = ObjectIdentifier(engine)
            latest = engine
            if voiceProcessing { flicker() }
        }
        return engine
    }

    func isRunning(_ engine: FakeEngine) -> Bool { lock.withLock { running == ObjectIdentifier(engine) } }

    func startAgain(_ engine: FakeEngine) throws {
        lock.withLock {
            state.startsAgain += 1
            running = ObjectIdentifier(engine)
            if engine.isVoiceProcessingOn { flicker() }
        }
    }

    func stopped(_ engine: FakeEngine) {
        lock.withLock {
            if Thread.isMainThread { state.workOnMain += 1 }
            if running == ObjectIdentifier(engine) { running = nil }
        }
    }

    /// iOS stops it.
    func kill() { lock.withLock { running = nil } }

    func ended(onMain: Bool) {
        lock.withLock {
            state.ends += 1
            if onMain { state.endsOnMain += 1 }
        }
    }
}

@MainActor
final class VoiceAudioTests: XCTestCase {
    private let clock = TestClock()
    private var lab: EngineLab!
    private var audio: VoiceAudio!
    private var losses = 0
    private var failures = 0
    private var isQuiet = true
    private var glassesLost = 0
    private var usesUpstreamOptions = false

    override func setUp() async throws {
        let lab = EngineLab()
        self.lab = lab
        let clock = clock
        let session = PocketAudioSession(
            activate: { upstream in
                lab.set {
                    $0.activations += 1
                    $0.usesUpstreamOptions = upstream
                }
            },
            deactivate: { lab.set { $0.deactivations += 1 } },
            preferGlasses: {},
            devices: { lab.counts.devices }, inputName: { lab.counts.devices.input ?? "" },
            isHandsFree: { lab.counts.isHandsFree },
            isPrivate: { lab.counts.isPrivate }
        )
        let host = VoiceEngineHost(
            session: session,
            make: { voiceProcessing, _ in
                let engine = try lab.make(voiceProcessing: voiceProcessing)
                if lab.counts.postsChangeAtStart { engine.postChange() }
                return engine
            },
            queue: DispatchQueue(label: "test.engine-host"),
            releaseDelay: 0.01
        )
        audio = VoiceAudio(host: host, clock: clock, now: { clock.now.offset }, detector: nil) { [weak self] in
            self?.usesUpstreamOptions ?? false
        }
        audio.events.playbackLost = { [weak self] in self?.losses += 1 }
        audio.events.failed = { [weak self] in self?.failures += 1 }
        audio.events.glassesLost = { [weak self] in self?.glassesLost += 1 }
        audio.events.isQuiet = { [weak self] in self?.isQuiet ?? true }
    }

    override func tearDown() async throws {
        audio.stop(playing: nil)
        await audio.released()
        audio = nil
        lab = nil
    }

    /// Moves the clock in small steps. The engine's work is on a real queue, so it gets real time too.
    private func pass(_ duration: Duration) async {
        var left = duration
        while left > .zero {
            await breathe()
            if lab.tick() { changeRoute() }
            clock.advance(by: .milliseconds(100))
            left -= .milliseconds(100)
        }
        await breathe()
    }

    private func breathe() async {
        for _ in 0..<3 {
            await audio.released()
            for _ in 0..<5 { await Task.yield() }
        }
    }

    private func changeRoute() {
        NotificationCenter.default.post(name: AVAudioSession.routeChangeNotification, object: nil)
    }

    private func start() async throws {
        try await audio.start { _ in }
    }

    // MARK: The deadlock

    func testReplacingAnEngineThatIsPostingNeverBlocksTheMainThread() async throws {
        // Fails the test run instead of hanging it: a deadlocked main thread can't time out by itself.
        let watchdog = DispatchWorkItem { fatalError("The main thread is deadlocked, as in build 6.4") }
        DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: watchdog)
        defer { watchdog.cancel() }

        lab.set { $0.postsChangeAtStart = true }
        try await start()
        for round in 0..<10 {
            lab.engine?.postChange()
            lab.set { $0.devices.input = "microphone \(round)" }
            changeRoute()
            await pass(.milliseconds(600))
        }
        XCTAssertGreaterThanOrEqual(lab.counts.builds.count, 10)
        audio.stop(playing: nil)
        await audio.released()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(lab.counts.ends, lab.counts.builds.count, "every engine was released")
        XCTAssertEqual(lab.counts.endsOnMain, 0)
        XCTAssertEqual(lab.counts.workOnMain, 0)
    }

    func testAnObserverNeverHoldsUpThePoster() {
        let name = Notification.Name("openvision.test")
        let heard = expectation(description: "heard on the main actor")
        let token = AudioNotifications.observeOnMain(name) { heard.fulfill() }
        defer { NotificationCenter.default.removeObserver(token) }
        let posted = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            NotificationCenter.default.post(name: name, object: nil)
            posted.signal()
        }
        // The main thread is busy here, as it was in the crash.
        XCTAssertEqual(posted.wait(timeout: .now() + 5), .success)
        wait(for: [heard], timeout: 5)
    }

    // MARK: Restarts

    func testConfigurationChangesAloneDoNotRestart() async throws {
        lab.set { $0.postsChangeAtStart = true }
        try await start()
        for _ in 0..<10 {
            lab.engine?.postChange()
            changeRoute()
            await pass(.seconds(1))
        }
        XCTAssertEqual(lab.counts.builds, [true])
        XCTAssertEqual(lab.counts.startsAgain, 0)
        XCTAssertEqual(losses, 0)
    }

    func testAStoppedEngineIsStartedAgain() async throws {
        try await start()
        await pass(.seconds(1))
        lab.kill()
        lab.engine?.postChange()
        await pass(.seconds(1))
        XCTAssertEqual(lab.counts.builds, [true])
        XCTAssertEqual(lab.counts.startsAgain, 1)
        XCTAssertEqual(losses, 1, "what was playing is said again")
    }

    func testAnotherMicrophoneBuildsTheEngineAgain() async throws {
        try await start()
        await pass(.seconds(1))
        XCTAssertEqual(audio.inputName, "phone")
        lab.set { $0.devices = .init(input: "glasses", output: "glasses") }
        changeRoute()
        await pass(.seconds(1))
        XCTAssertEqual(lab.counts.builds, [true, true])
        XCTAssertEqual(audio.inputName, "glasses")
    }

    func testARouteThatNeverSettlesIsLookedAtAfterThreeSeconds() async throws {
        try await start()
        await pass(.seconds(3))
        lab.kill()
        for _ in 0..<45 {
            changeRoute()
            await pass(.milliseconds(100))
        }
        XCTAssertEqual(lab.counts.startsAgain, 1)
    }

    func testAMicrophoneThatIsGoneEndsListeningAndSaysSo() async throws {
        try await start()
        await pass(.seconds(1))
        lab.set {
            $0.refusesAll = true
            $0.devices.input = nil
        }
        changeRoute()
        await pass(.seconds(8))
        XCTAssertEqual(failures, 1)
        XCTAssertLessThanOrEqual(lab.counts.builds.count, 1 + 2 * AudioRestartPolicy.limit)
    }

    func testStopDuringAStartWins() async throws {
        let starting = Task { try await self.start() }
        while lab.counts.activations == 0 { await Task.yield() }
        audio.stop(playing: nil)
        await breathe()
        do {
            try await starting.value
            XCTFail("it was stopped")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertFalse(lab.engine?.isRunning ?? false)
        XCTAssertGreaterThanOrEqual(lab.counts.deactivations, 1)
    }

    func testLostGlassesAreAnnouncedOnceThePhoneListens() async throws {
        lab.set {
            $0.devices = .init(input: "glasses", output: "glasses")
            $0.isHandsFree = true
        }
        try await start()
        // Long after voice processing's start, which can move the route for a moment.
        await pass(.seconds(3))
        XCTAssertTrue(audio.usesGlasses)
        lab.set {
            $0.devices = .init(input: "phone", output: "speaker")
            $0.isHandsFree = false
        }
        changeRoute()
        await pass(.seconds(1))
        XCTAssertEqual(glassesLost, 1)
        XCTAssertFalse(audio.usesGlasses)
    }

    // MARK: After an interruption

    func testTheMicrophoneIsTriedForSecondsAfterAnInterruption() async throws {
        try await start()
        audio.pause(playing: nil)
        lab.set { $0.refusesAll = true }
        var isBack: Bool?
        audio.resume { isBack = $0 }
        await pass(.seconds(3))
        XCTAssertNil(isBack, "still trying")
        lab.set { $0.refusesAll = false }
        await pass(.seconds(4))
        XCTAssertEqual(isBack, true)
    }

    func testARefusedMicrophoneIsGivenUp() async throws {
        try await start()
        audio.pause(playing: nil)
        lab.set { $0.refusesAll = true }
        var isBack: Bool?
        audio.resume { isBack = $0 }
        await pass(.seconds(12))
        XCTAssertEqual(isBack, false)
    }

    func testTheSessionIsFreeOnceReleased() async throws {
        try await start()
        audio.stop(playing: .stopped)
        await audio.released()
        XCTAssertEqual(lab.counts.deactivations, 1)
    }

    /// Stop at every moment of a start: the engine's start must never overtake it.
    func testTheMicrophoneIsNeverLeftOnAfterStop() async throws {
        for round in 0..<100 {
            let before = lab.counts.activations
            let starting = Task { try await self.start() }
            while lab.counts.activations == before { await Task.yield() }
            for _ in 0..<(round % 5) { await Task.yield() }
            audio.stop(playing: nil)
            _ = await starting.result
            await breathe()
            XCTAssertFalse(lab.engine?.isRunning ?? false, "round \(round)")
        }
    }

    // MARK: Voice processing

    func testAStartThatFailsInARouteChangeKeepsVoiceProcessing() async throws {
        lab.set { $0.refusals = 2 }
        let starting = Task { try await self.start() }
        await pass(.seconds(2))
        try await starting.value
        XCTAssertEqual(lab.counts.builds, [true, true, true])
        XCTAssertTrue(audio.isVoiceProcessingOn)
    }

    func testVoiceProcessingIsTriedAgainOnceItIsQuiet() async throws {
        lab.set { $0.refusals = 4 }
        isQuiet = false
        let starting = Task { try await self.start() }
        await pass(.seconds(3))
        try await starting.value
        XCTAssertFalse(audio.isVoiceProcessingOn)
        let builds = lab.counts.builds.count
        await pass(.seconds(8))
        XCTAssertEqual(lab.counts.builds.count, builds, "not while someone speaks")
        isQuiet = true
        await pass(.seconds(2))
        XCTAssertEqual(lab.counts.builds.count, builds + 1)
        XCTAssertTrue(audio.isVoiceProcessingOn)
    }

    // MARK: The speaker option (decision 121)

    func testTheSpeakerIsAskedForOnlyWithoutTheGlasses() {
        let glasses = PocketAudioSession.options(hasHandsFree: true, usesUpstreams: false)
        XCTAssertFalse(glasses.contains(.defaultToSpeaker))
        let phone = PocketAudioSession.options(hasHandsFree: false, usesUpstreams: false)
        XCTAssertTrue(phone.contains(.defaultToSpeaker), "or it plays in the earpiece")
        XCTAssertEqual(phone.subtracting(.defaultToSpeaker), glasses, "nothing else differs")
        for hasHandsFree in [true, false] {
            XCTAssertEqual(PocketAudioSession.options(hasHandsFree: hasHandsFree, usesUpstreams: true), phone)
        }
    }

    // MARK: Other apps' sound (decision 132)

    /// Build 10.5: with Pocket mode on, videos in other apps were almost silent.
    func testOtherAppsPlayOnAtTheirOwnVolume() {
        for (hasHandsFree, usesUpstreams) in [(true, false), (false, false), (true, true), (false, true)] {
            let options = PocketAudioSession.options(hasHandsFree: hasHandsFree, usesUpstreams: usesUpstreams)
            XCTAssertFalse(options.contains(.duckOthers), "lowers them for as long as Pocket mode listens")
            XCTAssertTrue(options.contains(.mixWithOthers))
        }
    }

    func testTheyDipOnlyWhileSomebodySpeaksAndAsLittleAsPossible() {
        XCTAssertTrue(OtherAudio.ducking.enableAdvancedDucking.boolValue)
        XCTAssertEqual(OtherAudio.ducking.duckingLevel, .min)
        XCTAssertEqual(OtherAudio.summary(OtherAudio.ducking), "advanced ducking on, minimum level")
    }

    /// Decision 136: nothing private may go on when the glasses' Bluetooth goes, not even until the route
    /// has settled.
    func testTheOutputIsPrivateOnlyOnceItIsKnownToBe() async throws {
        var changes = 0
        audio.events.routeChanged = { changes += 1 }
        XCTAssertFalse(audio.isPrivate)
        lab.set { $0.isPrivate = true }
        try await start()
        await pass(.seconds(4))
        XCTAssertTrue(audio.isPrivate)
        XCTAssertEqual(changes, 0)

        lab.set { $0.isPrivate = false }
        changeRoute()
        await breathe()
        XCTAssertEqual(changes, 1, "at once")
        XCTAssertFalse(audio.isPrivate, "and not before it was looked at")
        await pass(.seconds(4))
        XCTAssertFalse(audio.isPrivate)

        lab.set { $0.isPrivate = true }
        changeRoute()
        await pass(.seconds(4))
        XCTAssertTrue(audio.isPrivate)
        audio.stop(playing: nil)
        XCTAssertFalse(audio.isPrivate)
    }

    func testDiagnosticsCanAskTheEngineAboutOtherAudio() async throws {
        try await start()
        XCTAssertEqual(audio.otherAudio, "ducks a little")
        audio.stop(playing: nil)
        XCTAssertNil(audio.otherAudio)
    }

    func testTheSwitchIsReadAtEachStart() async throws {
        try await start()
        XCTAssertEqual(lab.counts.usesUpstreamOptions, false)
        audio.stop(playing: nil)
        await audio.released()
        usesUpstreamOptions = true
        try await start()
        XCTAssertEqual(lab.counts.usesUpstreamOptions, true)
    }

    // MARK: The glasses' flicker (build 8.5)

    /// 14:20: every start with voice processing threw the route off the glasses for a moment.
    func testVoiceProcessingsOwnRouteChangeIsNotAFailure() async throws {
        lab.moveToGlasses()
        lab.set { $0.flickers = 3 }
        try await start()
        for _ in 0..<40 {
            await pass(.milliseconds(100))
            XCTAssertTrue(audio.usesGlasses, "glasses that come off now must still pause")
        }
        XCTAssertTrue(audio.isVoiceProcessingOn)
        XCTAssertTrue(lab.engine?.isRunning ?? false)
        XCTAssertFalse(lab.counts.builds.contains(false))
        XCTAssertEqual(glassesLost, 0, "they never went")
    }

    /// 14:20 again: the glasses come back to a phone that listens.
    func testVoiceProcessingComesBackWithTheGlasses() async throws {
        try await start()
        await pass(.seconds(3))
        lab.moveToGlasses()
        lab.set { $0.flickers = 3 }
        changeRoute()
        await pass(.seconds(8))
        XCTAssertTrue(audio.isVoiceProcessingOn)
        XCTAssertTrue(audio.usesGlasses)
        XCTAssertFalse(lab.counts.builds.contains(false))
    }

    /// 15:12: three starts within 1.4 s, before the glasses' microphone was ready.
    func testGlassesThatAreNotReadyYetKeepVoiceProcessing() async throws {
        try await start()
        await pass(.seconds(3))
        lab.moveToGlasses()
        lab.set { $0.notReady = 18 }
        changeRoute()
        await pass(.seconds(4))
        XCTAssertTrue(audio.isVoiceProcessingOn)
        XCTAssertFalse(lab.counts.builds.contains(false))
        XCTAssertEqual(failures, 0)
    }

    func testARetrySurvivesItsOwnRouteChange() async throws {
        lab.moveToGlasses()
        lab.set { $0.refusals = 4 }
        isQuiet = false
        let starting = Task { try await self.start() }
        await pass(.seconds(3))
        try await starting.value
        XCTAssertFalse(audio.isVoiceProcessingOn)
        lab.set {
            $0.refusals = 0
            $0.flickers = 1
        }
        isQuiet = true
        await pass(.seconds(9))
        XCTAssertTrue(audio.isVoiceProcessingOn)
        XCTAssertEqual(glassesLost, 0)
    }

    func testGlassesThatReallyGoWhileVoiceProcessingStartsAreLost() async throws {
        lab.moveToGlasses()
        try await start()
        lab.set {
            $0.devices = .init(input: "phone", output: "speaker")
            $0.isHandsFree = false
        }
        lab.kill()
        changeRoute()
        await pass(.seconds(4))
        XCTAssertFalse(audio.usesGlasses)
        XCTAssertEqual(glassesLost, 1)
        XCTAssertTrue(lab.engine?.isRunning ?? false)
    }
}
