// OpenVision OC - BuildInfoTests.swift
// The version line in Settings, About (BuildInfo; device test D1).

import XCTest
@testable import OpenVision

final class BuildInfoTests: XCTestCase {

    func testVersionBuildAndCommit() {
        let info: [String: Any] = [
            "CFBundleShortVersionString": "2.14.0",
            "CFBundleVersion": "57.2",
            "OCCommit": "1a2b3c4"
        ]
        XCTAssertEqual(BuildInfo.summary(info), "2.14.0 (57.2) · 1a2b3c4")
    }

    func testNoCommitWhenTheBuildSetNone() {
        // Outside testflight.yml, OC_COMMIT isn't set and Info.plist's $(OC_COMMIT) becomes "".
        let info: [String: Any] = ["CFBundleShortVersionString": "2.14.0", "CFBundleVersion": "15", "OCCommit": ""]
        XCTAssertEqual(BuildInfo.summary(info), "2.14.0 (15)")
    }

    func testNoCommitKey() {
        let info: [String: Any] = ["CFBundleShortVersionString": "2.14.0", "CFBundleVersion": "15"]
        XCTAssertEqual(BuildInfo.summary(info), "2.14.0 (15)")
    }

    func testMissingVersionAndBuild() {
        XCTAssertEqual(BuildInfo.summary([:]), "? (?)")
    }

    func testTheAppsInfoPlistHasTheCommitKey() {
        // The test host is the app, so this is the Info.plist testflight.yml fills in.
        XCTAssertNotNil(Bundle.main.infoDictionary?["OCCommit"] as? String)
        XCTAssertEqual(BuildInfo.current, BuildInfo.summary(Bundle.main.infoDictionary ?? [:]))
    }
}
