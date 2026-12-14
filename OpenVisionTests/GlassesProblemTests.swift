// OpenVision OC - GlassesProblemTests.swift
// Toolkit 1.1's errors as messages on screen (OpenVision/OC/Glasses/GlassesProblem.swift; decisions
// 73 and 74), Developer Mode, the Meta AI link filter and the glasses state line.

import MWDATCamera
import MWDATCore
import XCTest
@testable import OpenVision

final class GlassesProblemTests: XCTestCase {

    func testRenamedStreamErrorsHaveTheirOwnMessages() {
        XCTAssertEqual(GlassesProblem(StreamError.thermalHot), .tooHot)
        XCTAssertEqual(GlassesProblem(StreamError.batteryLow), .batteryLow)
        XCTAssertEqual(GlassesProblem(StreamError.peakPowerLimit), .peakPower)
        XCTAssertEqual(GlassesProblem(StreamError.photoCaptureFailed).message, "Couldn't take a photo. Try again.")
        let messages = [GlassesProblem.tooHot, .batteryLow, .peakPower, .photoFailed].map(\.message)
        XCTAssertEqual(Set(messages).count, messages.count, "each says something different")
    }

    func testADeviceIDNeverReachesAMessageOrKind() {
        let problem = GlassesProblem(StreamError.deviceNotConnected("4F2A-DEVICE-ID"))
        XCTAssertEqual(problem, .notConnected)
        XCTAssertFalse(problem.message.contains("4F2A"))
        XCTAssertFalse(problem.kind.contains("4F2A"))
    }

    func testInsufficientSDKVersionIsTerminal() {
        let problem = GlassesProblem(DeviceSessionError.insufficientSDKVersion)
        XCTAssertEqual(problem, .sdkTooOld)
        XCTAssertTrue(problem.isTerminal)
        XCTAssertTrue(problem.message.contains("too old for your glasses"), problem.message)
        XCTAssertFalse(GlassesProblem.tooHot.isTerminal)
    }

    func testNotRegisteredSaysWhereToRegister() {
        let problem = GlassesProblem(DeviceSessionError.notRegistered)
        XCTAssertEqual(problem, .notRegistered)
        XCTAssertTrue(problem.message.contains("Register App"), problem.message)
    }

    func testUnauthorizedDependsOnTheMode() {
        let developer = GlassesProblem(RegistrationError.unauthorized, developerMode: true)
        let production = GlassesProblem(RegistrationError.unauthorized, developerMode: false)
        XCTAssertEqual(developer.kind, "unauthorized")
        XCTAssertTrue(developer.message.contains("Developer Mode"), developer.message)
        XCTAssertTrue(production.message.contains("app id or client token"), production.message)
        XCTAssertEqual(GlassesProblem(RegistrationError.alreadyRegistered, developerMode: true), .alreadyRegistered)
    }

    func testAnyErrorFindsItsMapping() {
        XCTAssertEqual(GlassesProblem.from(DeviceSessionError.thermalCritical), .tooHot)
        XCTAssertEqual(GlassesProblem.from(RegistrationRequestError.alreadyHandled), .registrationRequestInvalid)
        XCTAssertEqual(GlassesProblem.from(GlassesProblem.batteryLow), .batteryLow)
        XCTAssertEqual(GlassesProblem.from(URLError(.timedOut)).kind, "NSURLErrorDomain -1001")
        XCTAssertEqual(GlassesProblem.photoFailed.localizedDescription, GlassesProblem.photoFailed.message)
    }

    func testDeveloperMode() {
        func info(_ appID: String) -> [String: Any] { ["MWDAT": ["MetaAppID": appID]] }
        XCTAssertTrue(GlassesProblem.isDeveloperMode(info: info("0")))
        XCTAssertTrue(GlassesProblem.isDeveloperMode(info: info("")))
        XCTAssertTrue(GlassesProblem.isDeveloperMode(info: info("$(META_APP_ID)")))
        XCTAssertTrue(GlassesProblem.isDeveloperMode(info: [:]))
        XCTAssertFalse(GlassesProblem.isDeveloperMode(info: info("1234567890")))
    }

    func testThisBuildUsesDeveloperModeAndOptsOutOfMetaAnalytics() throws {
        // CI builds from Config.xcconfig.example, whose META_APP_ID is 0, as TestFlight builds do
        // until the Meta secrets exist (decisions 65 and 80).
        XCTAssertTrue(GlassesProblem.isDeveloperMode())
        let mwdat = try XCTUnwrap(Bundle.main.infoDictionary?["MWDAT"] as? [String: Any])
        let analytics = try XCTUnwrap(mwdat["Analytics"] as? [String: Any])
        XCTAssertEqual(analytics["OptOut"] as? Bool, true)
        XCTAssertNil(mwdat["CrashReporting"], "toolkit 1.1 removed it; Analytics > OptOut covers both")
    }

    func testOnlyMetaAILinksReachTheToolkit() throws {
        let callback = try XCTUnwrap(URL(string: "openvisionoc://?metaWearablesAction=register&flow=abc"))
        let other = try XCTUnwrap(URL(string: "openvisionoc://settings?tab=voice"))
        XCTAssertTrue(GlassesManager.isMetaAICallback(callback))
        XCTAssertFalse(GlassesManager.isMetaAICallback(other))
    }

    func testRegistrationStatesHaveFixedNames() {
        XCTAssertEqual(RegistrationState.registered.logName, "registered")
        XCTAssertEqual(RegistrationState.unavailable.logName, "unavailable")
    }

    func testStateSummaryRoundsTheBattery() {
        let state = DeviceState(
            linkState: .connected, compatibility: .compatible, batteryLevel: 87, chargingState: .charging,
            donState: .donned, hingeState: .open, thermalLevel: .light
        )
        XCTAssertEqual(GlassesStateMonitor.summary(state, batteryStep: 10),
                       "battery 80% charging, worn, open, thermal light, connected, compatible")
        XCTAssertEqual(GlassesStateMonitor.summary(DeviceState()),
                       "battery ?, worn ?, hinges ?, thermal unknown, disconnected, undefined")
    }
}
