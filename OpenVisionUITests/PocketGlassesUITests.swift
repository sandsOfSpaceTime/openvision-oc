// OpenVision OC - PocketGlassesUITests.swift
// Taking the glasses off pauses Pocket mode, and putting them back on goes on (docs/fork/PLAN.md section
// 12, layer 4). The glasses are Meta's mock; the microphone and the pairing are silent stand-ins
// (OC/Voice/SilentPocketMode.swift).

import XCTest

@MainActor
final class PocketGlassesUITests: MockGlassesUITestCase {
    override var arguments: [String] { ["--silent-pocket-mode"] }

    func testTakingTheGlassesOffPausesPocketMode() async throws {
        let glasses = try await wearGlasses()

        app.tabBars.buttons["Voice"].tap()
        tap("voice.start")
        let state = element("voice.state")
        let isArmed = await waitForLabel(state, timeout: 15) { $0.hasPrefix("Say") }
        XCTAssertTrue(isArmed, "saw \"\(state.label)\"")

        try await glasses.doff()
        let isPaused = await waitForLabel(state, timeout: 15) { $0 == "Paused" }
        XCTAssertTrue(isPaused, "saw \"\(state.label)\"")

        try await glasses.don()
        let isBack = await waitForLabel(state, timeout: 15) { $0.hasPrefix("Say") }
        XCTAssertTrue(isBack, "saw \"\(state.label)\"")

        tap("voice.start")
        let isOff = await waitForLabel(state, timeout: 5) { $0 == "Off" }
        XCTAssertTrue(isOff, "saw \"\(state.label)\"")
    }
}
