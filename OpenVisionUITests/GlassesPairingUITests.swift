// OpenVision OC - GlassesPairingUITests.swift
// The first UI test (docs/fork/PLAN.md section 12, layer 4; decision 81): with Meta's mock glasses,
// register through Settings → Glasses → Register App, pair, power on and wear the glasses, and see
// them in Glasses and in Diagnostics.

import XCTest

@MainActor
final class GlassesPairingUITests: MockGlassesUITestCase {
    func testRegisterAndPairMockGlasses() async throws {
        _ = try await wearGlasses()

        goBack()
        tap("settings.diagnostics")
        let registration = element("diagnostics.registration")
        let registered = await waitForLabel(registration, timeout: 10) { $0.lowercased() == "registered" }
        XCTAssertTrue(registered, "Diagnostics shows the registration, saw \"\(registration.label)\"")
        let devices = await waitForLabel(element("diagnostics.devices"), timeout: 10) { $0 == "1" }
        XCTAssertTrue(devices, "Diagnostics shows one device")
        XCTAssertTrue(scrollDown(to: "diagnostics.export"), "Export is there")
    }
}
