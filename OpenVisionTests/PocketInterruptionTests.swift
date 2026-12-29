// OpenVision OC - PocketInterruptionTests.swift
// Pocket mode in a pocket (docs/fork/PLAN.md sections 7, 8 and 12): calls, a microphone iOS keeps, the
// app coming back on screen, the glasses coming off, their battery, and Siri.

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
        wear(false)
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
        XCTAssertEqual(pocketMode.state, .paused(.glassesOff))
        XCTAssertTrue(rig.audio.isRunning, "an app without sound would be suspended")
        XCTAssertTrue(rig.audio.isMuted)
        XCTAssertEqual(rig.audio.played.last, .stopped)
        wear(nil)
        XCTAssertEqual(pocketMode.state, .paused(.glassesOff))
        wear(true)
        XCTAssertEqual(pocketMode.state, .armed)
        XCTAssertFalse(rig.audio.isMuted)
        XCTAssertEqual(rig.audio.played.last, .armed)
    }

    func testOnThePhonesMicrophoneTheGlassesDoNotMatter() async throws {
        wear(true)
        _ = try await rig.armed()
        rig.audio.usesGlasses = false
        wear(false)
        XCTAssertEqual(pocketMode.state, .armed)
    }

    func testForgottenGlassesEndListeningAfterTenMinutes() async throws {
        wear(true)
        _ = try await rig.armed()
        wear(false)
        for _ in 0..<61 where pocketMode.state != .off {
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
