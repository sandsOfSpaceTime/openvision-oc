// OpenVision OC - PocketVoiceUITests.swift
// The Voice tab on a phone that isn't paired (docs/fork/PLAN.md section 7): Start says where to pair
// and doesn't listen.

import XCTest

@MainActor
final class PocketVoiceUITests: OpenVisionUITestCase {
    override func setUp() async throws {
        continueAfterFailure = false
        // Skip onboarding: an argument sets the @AppStorage default for this launch only.
        app.launchArguments = ["-hasCompletedOnboarding", "YES"]
        app.launch()
    }

    override func tearDown() async throws {
        app.terminate()
    }

    func testStartUnpairedSaysWhereToPair() async throws {
        dismissSystemAlerts()
        XCTAssertTrue(element("voice.state").waitForExistence(timeout: 10))
        tap("voice.start")
        XCTAssertTrue(element("voice.problem").waitForExistence(timeout: 5), "it says to pair first")
        XCTAssertEqual(element("voice.state").label, "Off")
    }

    func testTheRecognizerSaysWhenAChangeApplies() async throws {
        dismissSystemAlerts()
        openSettings()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Voice Control")).firstMatch
        for _ in 0..<4 where !row.waitForExistence(timeout: 3) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(row.exists)
        dismissSystemAlerts()
        row.tap()
        XCTAssertTrue(scrollDown(to: "voice.recognizer"))
        let note = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "A change applies the next time you start Pocket mode.")
        ).firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 5))
    }
}
