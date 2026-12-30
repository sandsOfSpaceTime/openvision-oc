// OpenVision OC - MockGlassesUITestCase.swift
// What the UI tests with Meta's mock glasses share. Follows the pattern of Meta's CameraAccess sample:
// the app, launched with --ui-testing, runs MockDeviceKit's test server (OC/Glasses/MockGlasses.swift),
// and MockDeviceTestClient drives it from here.

import MWDATMockDeviceTestClient
import XCTest

@MainActor
class MockGlassesUITestCase: OpenVisionUITestCase {
    private let portFile = NSTemporaryDirectory() + "mwdat_test_server_port_\(UUID().uuidString).txt"
    private(set) var client: MockDeviceTestClient?
    private var glasses: MockDeviceTestGlasses?

    /// More launch arguments.
    var arguments: [String] { [] }

    override func setUp() async throws {
        continueAfterFailure = false
        // Skip onboarding: an argument sets the @AppStorage default for this launch only.
        app.launchArguments = ["--ui-testing", "-hasCompletedOnboarding", "YES"] + arguments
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

    /// Registers through Settings, Glasses, then pairs, powers on and wears the glasses. Leaves the app
    /// on the Glasses screen.
    @nonobjc
    func wearGlasses() async throws -> MockDeviceTestGlasses {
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
        return glasses
    }
}
