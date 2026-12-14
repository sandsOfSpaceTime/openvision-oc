// OpenVision OC - MockGlasses.swift
// Debug builds only: when the UI tests launch the app with --ui-testing, the toolkit talks to Meta's
// mock glasses (MockDeviceKit) instead of real ones, and a test server lets the test pair, power on
// and wear them (OpenVisionUITests). Release builds neither link MWDATMockDevice nor compile this
// (decision 71); ci.yml and check_ipa.sh fail a build whose app contains it.

#if DEBUG
import Foundation
import MWDATMockDevice

enum MockGlasses {
    static let launchArgument = "--ui-testing"
    /// Where the test server writes its port, for the UI test's MockDeviceTestClient.
    static let portFileVariable = "MWDAT_TEST_SERVER_PORT_FILE"

    /// Call after Wearables.configure() and before anything uses Wearables.shared.
    static func enableIfUITesting(_ process: ProcessInfo = .processInfo) {
        guard process.arguments.contains(launchArgument) else { return }
        // Unregistered, so the test registers through the app's own Register App button.
        MockDeviceKit.shared.enable(config: MockDeviceKitConfig(initiallyRegistered: false))
        let portFile = process.environment[portFileVariable]
        OCLog.info(.glasses, "Mock glasses on for UI tests")
        Task {
            do {
                let port = try await MockDeviceKit.shared.startTestServer(portFilePath: portFile)
                OCLog.info(.glasses, "Mock glasses test server on port \(port)")
            } catch {
                OCLog.error(.glasses, "Mock glasses test server didn't start: \(error: error)")
            }
        }
    }
}
#endif
