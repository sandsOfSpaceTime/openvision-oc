// OpenVision OC - GlassesPairingUITests.swift
// The first UI test (docs/fork/PLAN.md section 12, layer 4; decision 81): with Meta's mock glasses,
// register through Settings → Glasses → Register App, pair, power on and wear the glasses, and see
// them in Glasses and in Diagnostics. Follows the pattern of Meta's CameraAccess sample: the app,
// launched with --ui-testing, runs MockDeviceKit's test server (OC/Glasses/MockGlasses.swift), and
// MockDeviceTestClient drives it from here.

import MWDATMockDeviceTestClient
import XCTest

@MainActor
final class GlassesPairingUITests: XCTestCase {
    private let app = XCUIApplication()
    private let portFile = NSTemporaryDirectory() + "mwdat_test_server_port_\(UUID().uuidString).txt"
    private var client: MockDeviceTestClient?
    private var glasses: MockDeviceTestGlasses?

    override func setUp() async throws {
        continueAfterFailure = false
        // Skip onboarding: an argument sets the @AppStorage default for this launch only.
        app.launchArguments = ["--ui-testing", "-hasCompletedOnboarding", "YES"]
        app.launchEnvironment["MWDAT_TEST_SERVER_PORT_FILE"] = portFile
        app.launch()
        // After launch, so the app has had time to write the port file.
        let client = MockDeviceTestClient(portFilePath: portFile)
        self.client = client
        let reachable = await client.waitForServer(timeout: 30)
        XCTAssertTrue(reachable, "the app should start the mock glasses' test server")
    }

    override func tearDown() async throws {
        if let client, let glasses {
            try? await client.kit.unpairDevice(glasses)
        }
        glasses = nil
        client = nil
        app.terminate()
        try? FileManager.default.removeItem(atPath: portFile)
    }

    func testRegisterAndPairMockGlasses() async throws {
        let client = try XCTUnwrap(client)
        dismissSystemAlerts()

        openSettings()
        tap("settings.glasses")
        tap("glasses.register")
        XCTAssertTrue(element("glasses.registered").waitForExistence(timeout: 30), "registered with the mock glasses")

        let glasses = try await client.kit.pairGlasses()
        self.glasses = glasses
        try await glasses.powerOn()
        try await glasses.don()

        let count = element("glasses.deviceCount")
        let paired = await waitForLabel(count, timeout: 30) { $0 == "1" }
        XCTAssertTrue(paired, "one connected device, saw \"\(count.exists ? count.label : "nothing")\"")

        goBack()
        tap("settings.diagnostics")
        let registration = element("diagnostics.registration")
        let registered = await waitForLabel(registration, timeout: 10) { $0.lowercased() == "registered" }
        XCTAssertTrue(registered, "Diagnostics shows the registration, saw \"\(registration.label)\"")
        let devices = await waitForLabel(element("diagnostics.devices"), timeout: 10) { $0 == "1" }
        XCTAssertTrue(devices, "Diagnostics shows one device")
        XCTAssertTrue(element("diagnostics.export").waitForExistence(timeout: 5), "Export is there")
    }

    // MARK: - Helpers

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func tap(_ identifier: String, timeout: TimeInterval = 15) {
        let target = element(identifier)
        XCTAssertTrue(target.waitForExistence(timeout: timeout), "\(identifier) should appear")
        dismissSystemAlerts()
        target.tap()
    }

    private func openSettings() {
        let tab = app.tabBars.buttons["Settings"]
        if tab.waitForExistence(timeout: 15) {
            tab.tap()
        } else {
            app.buttons["Settings"].firstMatch.tap()
        }
    }

    private func goBack() {
        let back = app.navigationBars.buttons["Settings"]
        if back.exists {
            back.tap()
        } else {
            app.navigationBars.buttons.element(boundBy: 0).tap()
        }
    }

    private func waitForLabel(_ target: XCUIElement, timeout: TimeInterval, _ matches: (String) -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if target.exists, matches(target.label) { return true }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return false
    }

    /// The app asks for speech, microphone, notification and location access at launch; decline
    /// whatever system alert is up, so it doesn't cover the screen.
    private func dismissSystemAlerts() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for _ in 0..<6 {
            let alert = springboard.alerts.firstMatch
            guard alert.waitForExistence(timeout: 2) else { return }
            let choices = ["Don’t Allow", "Don't Allow", "Not Now", "OK", "Allow"]
            guard let choice = choices.first(where: { alert.buttons[$0].exists }) else { return }
            alert.buttons[choice].tap()
        }
    }
}
