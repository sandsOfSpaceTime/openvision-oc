// OpenVision OC - GlassesPairingUITests.swift
// The first UI test (docs/fork/PLAN.md section 12, layer 4; decision 81): with Meta's mock glasses,
// register through Settings → Glasses → Register App, pair, power on and wear the glasses, and see
// them in Glasses and in Diagnostics. Follows the pattern of Meta's CameraAccess sample: the app,
// launched with --ui-testing, runs MockDeviceKit's test server (OC/Glasses/MockGlasses.swift), and
// MockDeviceTestClient drives it from here.

import MWDATMockDeviceTestClient
import XCTest

@MainActor
final class GlassesPairingUITests: OpenVisionUITestCase {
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
}
