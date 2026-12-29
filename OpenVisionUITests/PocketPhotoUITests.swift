// OpenVision OC - PocketPhotoUITests.swift
// Photos with Meta's mock glasses (docs/fork/PLAN.md section 12, layer 4): the standalone photo, a second
// one on the resumed session, the stream when the first way fails, and what the glasses refuse. The
// button is SilentPocketMode.swift's; what Pocket mode says and sends is tested in OpenVisionTests.

import MWDATMockDeviceTestClient
import XCTest

@MainActor
final class PocketPhotoUITests: MockGlassesUITestCase {
    override var arguments: [String] { ["--silent-pocket-mode"] }

    /// Glasses on, with pictures behind their camera, and Pocket mode armed.
    @nonobjc
    private func arm() async throws -> MockDeviceTestGlasses {
        let glasses = try await wearGlasses()
        // In the app's bundle, Debug builds only: the name keeps them out of a Release build.
        try await glasses.services.camera.setCameraFeed(resourceName: "MWDATMockDevice-feed", ext: "mp4")
        try await glasses.services.camera.setCapturedImage(resourceName: "MWDATMockDevice-stream", ext: "jpg")
        try await glasses.services.cameraCapture.setCapturedPhoto(
            resourceName: "MWDATMockDevice-standalone", ext: "jpg"
        )
        app.tabBars.buttons["Voice"].tap()
        tap("voice.start")
        let state = element("voice.state")
        let isArmed = await waitForLabel(state, timeout: 15) { $0.hasPrefix("Say") }
        XCTAssertTrue(isArmed, "saw \"\(state.label)\"")
        return glasses
    }

    /// Takes a photo and returns how it went.
    @nonobjc
    private func takePhoto() async -> String {
        element("mock.photo").tap()
        let result = element("mock.photoResult")
        // The tap has to arrive before the last photo's result can be told from this one's.
        try? await Task.sleep(for: .milliseconds(300))
        let isDone = await waitForLabel(result, timeout: 60) { $0 != "taking" && $0 != "none" }
        XCTAssertTrue(isDone, "saw \"\(result.label)\"")
        return result.label
    }

    func testBothWaysToTakeAPhoto() async throws {
        let glasses = try await arm()
        let first = await takePhoto()
        XCTAssertTrue(first.hasPrefix("standalone") && first.contains(", new, 1600 x 1200"), first)

        // Right away: the session may still be pausing.
        let second = await takePhoto()
        XCTAssertTrue(second.hasPrefix("standalone") && second.contains(", resumed, 1600 x 1200"), second)

        try await glasses.services.cameraCapture.simulateCaptureFailure()
        let third = await takePhoto()
        XCTAssertTrue(third.hasPrefix("stream, resumed, 1200 x 1600"), third)
    }

    func testRefusedPhotosSayWhyAndListeningGoesOn() async throws {
        let glasses = try await arm()
        let permissions = try XCTUnwrap(client).kit.permissions
        try await permissions.set(.camera, .denied)
        try await permissions.setRequestResult(.camera, result: .denied)
        let denied = await takePhoto()
        XCTAssertTrue(denied.contains("Camera access is off"), denied)
        try await permissions.set(.camera, .granted)

        try await glasses.setThermalLevel(.critical)
        let hot = await takePhoto()
        XCTAssertTrue(hot.contains("too hot"), hot)
        try await glasses.setThermalLevel(.none)
        await assertPhotosWorkAgain()
    }

    func testALowBatteryRefusesPhotos() async throws {
        let glasses = try await arm()
        try await glasses.setBatteryLevel(2)
        let empty = await takePhoto()
        XCTAssertTrue(empty.contains("battery"), empty)
        try await glasses.setBatteryLevel(80)
        await assertPhotosWorkAgain()
    }

    @nonobjc
    private func assertPhotosWorkAgain() async {
        XCTAssertTrue(element("voice.state").label.hasPrefix("Say"), "voice goes on")
        let photo = await takePhoto()
        XCTAssertTrue(photo.contains("1600 x 1200"), "and photos do, once the glasses allow them: \(photo)")
    }
}
