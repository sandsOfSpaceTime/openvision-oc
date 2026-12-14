// OpenVision OC - GatewayScreensUITests.swift
// The OpenClaw screens open and work on a phone that isn't paired (docs/fork/PLAN.md section 6):
// the Chat tab says where to pair, and the pairing sheet refuses an address that isn't wss://. The
// connection itself is tested against a scripted gateway in OpenVisionTests.

import XCTest

@MainActor
final class GatewayScreensUITests: OpenVisionUITestCase {
    override func setUp() async throws {
        continueAfterFailure = false
        // Skip onboarding: an argument sets the @AppStorage default for this launch only.
        app.launchArguments = ["-hasCompletedOnboarding", "YES"]
        app.launch()
    }

    override func tearDown() async throws {
        app.terminate()
    }

    func testPairingRefusesAnUnencryptedAddress() async throws {
        dismissSystemAlerts()
        app.tabBars.buttons["Chat"].tap()
        XCTAssertTrue(app.staticTexts["Not paired yet"].waitForExistence(timeout: 10))

        openSettings()
        tapRow("AI Backend")
        tapRow("OpenClaw Settings")
        tap("openclaw.pair")
        tap("pairing.address")
        element("pairing.address").typeText("ws://gateway.example")
        tap("pairing.token")
        element("pairing.token").typeText("test-token")
        tap("pairing.pair")
        XCTAssertTrue(element("pairing.problem").waitForExistence(timeout: 5), "only wss:// is accepted")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(element("openclaw.pair").waitForExistence(timeout: 5))
    }

    /// Taps a row of upstream's settings, which have no identifiers.
    private func tapRow(_ title: String) {
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "\(title) should appear")
        row.tap()
    }
}
