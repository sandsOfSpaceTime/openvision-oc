// OpenVision OC - PocketInterruptionTests.swift
// Pocket mode in a pocket (docs/fork/PLAN.md sections 7, 8 and 12): calls, a microphone iOS keeps, the
// app coming back on screen, the glasses coming off, their battery, and Siri.

import AVFoundation
import OVCore
import XCTest
@testable import OpenVision

@MainActor
final class PocketInterruptionTests: XCTestCase {
    private let rig = PocketRig()
    private var pocketMode: PocketModeController { rig.pocketMode }

    override func tearDown() async throws {
        rig.tearDown()
    }

    private func wear(_ isWorn: Bool?, battery: Int? = 80) {
        rig.glasses.send(GlassesReading(isWorn: isWorn, battery: battery))
    }

    /// Long enough off to count.
    private func takeOff() async {
        wear(false)
        await rig.pass(.milliseconds(2_100))
    }

    // MARK: Locked in a pocket

    func testTheAppMayPlayAndRecordInTheBackground() {
        let modes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String]
        XCTAssertEqual(modes?.contains("audio"), true)
    }

    func testTheConnectionStaysOpenThroughAPause() async throws {
        _ = try await rig.armed()
        rig.audio.events.interruptionBegan()
        XCTAssertTrue(rig.gateway.service.isVoiceSessionActive)
        rig.audio.events.interruptionEnded()
        await rig.eventually("armed") { pocketMode.state == .armed }
        XCTAssertTrue(rig.gateway.service.isVoiceSessionActive)
    }

    // MARK: Interruptions

    func testItSaysListeningAgainOnlyOnceItListens() async throws {
        _ = try await rig.armed()
        rig.audio.events.interruptionBegan()
        XCTAssertEqual(pocketMode.state, .paused(.interruption))
        XCTAssertEqual(rig.audio.played.last, .stopped)
        rig.audio.events.interruptionEnded()
        XCTAssertEqual(rig.speaker.spoken, [])
        await rig.eventually("armed") { pocketMode.state == .armed }
        XCTAssertTrue(rig.audio.isRunning)
        XCTAssertEqual(rig.speaker.spoken, ["Listening again."])
    }

    func testARefusedMicrophoneNotifiesAndStartsAgainOnScreen() async throws {
        _ = try await rig.armed()
        rig.isOnScreen = false
        rig.audio.events.interruptionBegan()
        rig.audio.error = VoiceAudioError.noMicrophone
        rig.audio.events.interruptionEnded()
        await rig.eventually("off") { pocketMode.state == .off }
        XCTAssertEqual(rig.audio.played.last, .stopped)
        XCTAssertEqual(rig.notifications, 1)
        XCTAssertEqual(pocketMode.lastStop, "the microphone didn't come back")

        rig.audio.error = nil
        rig.isOnScreen = true
        rig.cameOnScreen.send()
        await rig.eventually("armed") { pocketMode.state == .armed }
        XCTAssertEqual(rig.notifications, 0)
        XCTAssertNil(pocketMode.problem)
    }

    func testALongCallNotifiesAndTheAppOnScreenTriesAgain() async throws {
        _ = try await rig.armed()
        rig.audio.events.interruptionBegan()
        await rig.pass(.seconds(21))
        XCTAssertEqual(pocketMode.state, .paused(.interruption))
        XCTAssertEqual(rig.notifications, 1)
        // iOS never said that the call ended.
        rig.cameOnScreen.send()
        await rig.eventually("armed") { pocketMode.state == .armed }
        XCTAssertEqual(rig.notifications, 0)
    }

    func testStoppedByYouItStaysOffWhenTheAppComesBack() async throws {
        _ = try await rig.armed()
        pocketMode.stop(.button)
        XCTAssertEqual(rig.audio.played.last, .stopped)
        rig.cameOnScreen.send()
        await rig.settle()
        XCTAssertFalse(pocketMode.isRunning)
        XCTAssertEqual(rig.notifications, 0)
    }

    func testLostGlassesAreSaid() async throws {
        _ = try await rig.armed()
        rig.audio.events.glassesLost()
        XCTAssertEqual(pocketMode.state, .armed)
        XCTAssertEqual(rig.speaker.spoken, ["Listening again."])
    }

    /// Both kinds of recognizer: the older one starts a new task for each utterance.
    func testAPauseStartsTheTranscriptAfresh() async throws {
        _ = try await rig.gateway.connected()
        for hasTasks in [true, false] {
            rig.recognizer.hasTasks = hasTasks
            pocketMode.start()
            await rig.eventually("armed") { pocketMode.state == .armed }
            rig.audio.events.speechStarted()
            rig.hear("Hey")
            let utterances = rig.recognizer.utterances
            rig.audio.events.interruptionBegan()
            XCTAssertEqual(rig.recognizer.utterances, utterances + 1, "at the pause")
            // Late, from before the call.
            rig.hear("Hey Jarvis call home")
            rig.audio.events.interruptionEnded()
            await rig.eventually("armed") { pocketMode.state == .armed }
            await rig.pass(.seconds(1))
            XCTAssertEqual(pocketMode.wakes, 0)
            XCTAssertEqual(pocketMode.heardText, "")
            pocketMode.stop(.button)
            await rig.settle()
        }
    }

    func testABetterRecognizerNeverTakesOverWhilePaused() async throws {
        wear(true)
        _ = try await rig.armed()
        XCTAssertTrue(rig.recognizer.isQuiet())
        await takeOff()
        XCTAssertFalse(rig.recognizer.isQuiet(), "glasses off")
        wear(true)
        XCTAssertTrue(rig.recognizer.isQuiet())
        rig.audio.events.interruptionBegan()
        XCTAssertFalse(rig.recognizer.isQuiet(), "a call")
    }

    // MARK: The glasses

    func testGlassesOffPausesAndOnGoesOn() async throws {
        wear(true)
        _ = try await rig.armed()
        wear(false)
        await rig.pass(.milliseconds(1_900))
        XCTAssertEqual(pocketMode.state, .armed, "not yet 2 s")
        await rig.pass(.milliseconds(200))
        XCTAssertEqual(pocketMode.state, .paused(.glassesOff))
        XCTAssertTrue(rig.audio.isRunning, "an app without sound would be suspended")
        XCTAssertEqual(rig.audio.played.last, .stopped)
        wear(nil)
        XCTAssertEqual(pocketMode.state, .paused(.glassesOff))
        wear(true)
        XCTAssertEqual(pocketMode.state, .armed)
        XCTAssertEqual(rig.audio.played.last, .armed)
    }

    /// Build 9.1, 13:27:27: they said "not worn" for 1.7 s.
    func testAShortNotWornIsIgnored() async throws {
        wear(true)
        _ = try await rig.armed()
        wear(false)
        await rig.pass(.milliseconds(1_700))
        wear(true)
        await rig.pass(.seconds(2))
        XCTAssertEqual(pocketMode.state, .armed)
        XCTAssertEqual(rig.audio.played, [.armed])
    }

    /// Glasses can come off just before a call, and the pause for the call must not forget it.
    func testGlassesThatComeOffAsACallBeginsStillCount() async throws {
        wear(true)
        _ = try await rig.armed()
        wear(false)
        await rig.pass(.seconds(1))
        rig.audio.events.interruptionBegan()
        await rig.pass(.milliseconds(1_200))
        XCTAssertEqual(pocketMode.state, .paused([.interruption, .glassesOff]))
    }

    /// Build 9.1, 13:27:55 to 13:30:38: they said "not worn" on your face.
    func testTheWakePhraseWinsOverNotWorn() async throws {
        wear(true)
        let socket = try await rig.armed()
        await takeOff()
        await rig.say("What a nice day this is")
        XCTAssertEqual(pocketMode.state, .paused(.glassesOff))
        XCTAssertEqual(pocketMode.heardText, "")
        await rig.pass(.seconds(3))
        await rig.say("Hey Jarvis, what time is it?")
        await rig.pass(.seconds(1))
        let request = try await socket.nextRequest()
        XCTAssertEqual(request.params["message"]?.string, "[voice] what time is it?")
        XCTAssertEqual(rig.questions, ["what time is it?"])
        XCTAssertEqual(pocketMode.wakes, 1)
        // The glasses go on saying it, with a new battery level.
        wear(false, battery: 70)
        await rig.pass(.seconds(3))
        XCTAssertNotEqual(pocketMode.state, .paused(.glassesOff))
    }

    /// Build 10.5: "Hey Jarvis" was never recognised while they said "not worn", and nothing told a muted
    /// microphone from a recognizer that heard nothing (D43).
    func testDiagnosticsSaysWhatCameWhileNotWorn() async throws {
        wear(true)
        _ = try await rig.armed()
        XCTAssertFalse(pocketMode.diagnosticLines.contains { $0.contains("not worn") })
        try play(level: 1)
        await takeOff()
        let muted = "This \"not worn\" pause: 0 s, no sound from the microphone, speech heard 0x, recognizer results 0"
        XCTAssertTrue(pocketMode.diagnosticLines.contains(muted), "\(pocketMode.diagnosticLines)")

        try play(level: 0.001)
        try play(level: 0.1)
        try play(level: 0)
        await rig.say("What a nice day this is")
        await rig.pass(.milliseconds(1_700))
        wear(true)
        try play(level: 1)
        let heard = "Last \"not worn\" pause: 3 s, loudest sound -20 dB, speech heard 1x, recognizer results 2"
        XCTAssertTrue(pocketMode.diagnosticLines.contains(heard), "\(pocketMode.diagnosticLines)")
        OCLog.store.flush()
        XCTAssertTrue(OCLog.store.logText().contains(heard))
        XCTAssertFalse(OCLog.store.logText().contains("nice day"), "never the words")
    }

    /// The recognizer is checked then too: with no results, it may be deaf.
    func testSpeechWithoutResultsWhileNotWornIsNoticed() async throws {
        wear(true)
        _ = try await rig.armed()
        await takeOff()
        for _ in 0...PocketModeController.unheardLimit {
            rig.audio.events.speechStarted()
            await rig.pass(.milliseconds(500))
            rig.audio.events.speechEnded()
            await rig.pass(.milliseconds(500))
        }
        XCTAssertEqual(rig.recognizer.unheard, 1)
    }

    /// The microphone gives a sound this loud.
    private func play(level: Float) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 64))
        buffer.frameLength = 64
        try XCTUnwrap(buffer.floatChannelData)[0][3] = -level
        try XCTUnwrap(rig.audio.feed)(buffer)
    }

    func testGlassesLeftOffStillStopAfterTheWakePhrase() async throws {
        wear(true)
        _ = try await rig.armed()
        await takeOff()
        await rig.say("Hey Jarvis")
        await rig.pass(.seconds(7))
        XCTAssertEqual(pocketMode.state, .armed, "nothing was said after it")
        for _ in 0..<61 where pocketMode.state != .off {
            await rig.settle()
            rig.gateway.clock.advance(by: .seconds(10))
            await rig.settle()
        }
        XCTAssertEqual(pocketMode.state, .off)
        XCTAssertEqual(pocketMode.lastStop, "the glasses stayed off")
        XCTAssertEqual(rig.notifications, 1)
    }

    func testOnThePhonesMicrophoneTheGlassesDoNotMatter() async throws {
        wear(true)
        _ = try await rig.armed()
        rig.audio.usesGlasses = false
        await takeOff()
        XCTAssertEqual(pocketMode.state, .armed)
    }

    func testForgottenGlassesEndListeningAfterTenMinutes() async throws {
        wear(true)
        _ = try await rig.armed()
        wear(false)
        for _ in 0..<63 where pocketMode.state != .off {
            await rig.settle()
            rig.gateway.clock.advance(by: .seconds(10))
            await rig.settle()
        }
        XCTAssertEqual(pocketMode.state, .off)
        XCTAssertFalse(rig.audio.isRunning)
        XCTAssertEqual(rig.audio.played.last, .stopped)
        XCTAssertEqual(rig.notifications, 1)
        XCTAssertEqual(pocketMode.lastStop, "the glasses stayed off")
        // Only the notification, or Start, begins again.
        rig.cameOnScreen.send()
        await rig.settle()
        XCTAssertFalse(pocketMode.isRunning)
        pocketMode.startOnScreen()
        await rig.eventually("armed") { pocketMode.state == .armed }
    }

    func testALowBatteryIsSaidOnce() async throws {
        wear(true, battery: 14)
        _ = try await rig.armed()
        XCTAssertEqual(rig.speaker.spoken, ["Your glasses' battery is at 14 percent."])
        wear(true, battery: 12)
        XCTAssertEqual(rig.speaker.spoken.count, 1)
    }

    func testALowBatteryWaitsForTheRequest() async throws {
        _ = try await rig.armed()
        await rig.pass(.milliseconds(500))
        rig.hear("Hey Jarvis")
        XCTAssertEqual(pocketMode.state, .capturing)
        wear(true, battery: 10)
        XCTAssertEqual(rig.speaker.spoken, [])
        await rig.pass(.seconds(7))
        XCTAssertEqual(pocketMode.state, .armed)
        XCTAssertEqual(rig.speaker.spoken, ["Your glasses' battery is at 10 percent."])
    }

    // MARK: Siri, summaries and Diagnostics

    func testStartFromSiriWaitsForTheScreen() async throws {
        _ = try await rig.gateway.connected()
        rig.isOnScreen = false
        pocketMode.startOnScreen()
        await rig.settle()
        XCTAssertFalse(pocketMode.isRunning)
        rig.isOnScreen = true
        rig.cameOnScreen.send()
        await rig.eventually("armed") { pocketMode.state == .armed }
    }

    func testStopFromSiriWorksWhilePaused() async throws {
        _ = try await rig.armed()
        rig.audio.events.interruptionBegan()
        pocketMode.stop(.siri)
        XCTAssertEqual(pocketMode.state, .off)
        rig.audio.events.interruptionEnded()
        await rig.settle()
        XCTAssertFalse(pocketMode.isRunning)
        let lines = pocketMode.diagnosticLines
        XCTAssertTrue(lines.contains("Listening last stopped: Siri or Shortcuts"), "\(lines)")
    }

    /// Build 10.5: Siri opened the app, nothing listened, and the log had no trace of its command (D37).
    func testSirisCommandsAreOnRecord() async throws {
        _ = try await rig.gateway.connected()
        rig.isOnScreen = false
        pocketMode.siriAsked(to: .start)
        var lines = pocketMode.diagnosticLines
        XCTAssertTrue(lines.contains("Siri's last command: start, with the app off screen"), "\(lines)")
        rig.isOnScreen = true
        rig.cameOnScreen.send()
        await rig.eventually("armed") { pocketMode.state == .armed }
        pocketMode.siriAsked(to: .stop)
        XCTAssertEqual(pocketMode.state, .off)
        lines = pocketMode.diagnosticLines
        XCTAssertTrue(lines.contains("Siri's last command: stop, with the app on screen"), "\(lines)")
    }

    /// So that "start OpenVision" works even when Siri only opens the app (decision 135).
    func testItListensOnceTheAppOpensIfYouWantThat() async throws {
        rig.settings.startsWhenOpened = true
        _ = try await rig.gateway.connected()
        rig.isOnScreen = false
        pocketMode.appOpened()
        await rig.settle()
        XCTAssertFalse(pocketMode.isRunning, "not before it is on screen")
        rig.isOnScreen = true
        rig.cameOnScreen.send()
        await rig.eventually("armed") { pocketMode.state == .armed }

        pocketMode.stop(.button)
        pocketMode.appOpened()
        rig.cameOnScreen.send()
        await rig.settle()
        XCTAssertFalse(pocketMode.isRunning, "once for each launch")
    }

    func testOpeningTheAppStartsNothingOtherwise() async throws {
        pocketMode.appOpened()
        rig.settings.startsWhenOpened = true
        pocketMode.appOpened()
        await rig.settle()
        XCTAssertFalse(pocketMode.isRunning, "the setting was off when it opened")

        let other = PocketRig()
        defer { other.tearDown() }
        other.settings.startsWhenOpened = true
        other.pocketMode.appOpened()
        await other.settle()
        XCTAssertFalse(other.pocketMode.isRunning)
        XCTAssertNil(other.pocketMode.problem, "not paired yet")
        XCTAssertEqual(other.audio.played, [])
    }

    func testAStopWinsOverAnOpeningThatWaitsForTheScreen() async throws {
        rig.settings.startsWhenOpened = true
        _ = try await rig.gateway.connected()
        rig.isOnScreen = false
        pocketMode.appOpened()
        pocketMode.siriAsked(to: .stop)
        rig.isOnScreen = true
        rig.cameOnScreen.send()
        await rig.settle()
        XCTAssertFalse(pocketMode.isRunning)
    }

    func testWaitingSummariesRunWhenItStopsButNotForMeetingNotes() async throws {
        _ = try await rig.armed()
        pocketMode.stop(.meetingNotes)
        XCTAssertEqual(rig.stops, 0)
        pocketMode.start()
        await rig.eventually("armed") { pocketMode.state == .armed }
        pocketMode.stop(.button)
        XCTAssertEqual(rig.stops, 1)
    }
}
