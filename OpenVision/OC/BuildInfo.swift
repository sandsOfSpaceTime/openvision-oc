// OpenVision OC - BuildInfo.swift
// The version line in Settings, About: the version, the build number and the commit the build was
// made from, so a device-test report names the exact build (docs/fork/DEVICE-TESTS.md, D1).
// testflight.yml sets the build number to the run number and attempt, and Info.plist's OCCommit
// to the short commit hash (decision 60).

import Foundation

enum BuildInfo {
    /// "2.14.0 (57.2) · 1a2b3c4". A build without a commit, such as one made in Xcode, shows
    /// "2.14.0 (57.2)".
    static func summary(_ info: [String: Any]) -> String {
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        let commit = (info["OCCommit"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let line = "\(version) (\(build))"
        return commit.isEmpty ? line : "\(line) · \(commit)"
    }

    /// The running app's version line.
    static var current: String {
        summary(Bundle.main.infoDictionary ?? [:])
    }
}
