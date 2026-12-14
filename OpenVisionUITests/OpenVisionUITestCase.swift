// OpenVision OC - OpenVisionUITestCase.swift
// What the UI tests share: the app, finding and tapping elements, and the system's permission
// alerts (docs/fork/PLAN.md section 12, layer 4).

import XCTest

@MainActor
class OpenVisionUITestCase: XCTestCase {
    let app = XCUIApplication()

    func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    func tap(_ identifier: String, timeout: TimeInterval = 15) {
        let target = element(identifier)
        XCTAssertTrue(target.waitForExistence(timeout: timeout), "\(identifier) should appear")
        dismissSystemAlerts()
        target.tap()
    }

    func openSettings() {
        let tab = app.tabBars.buttons["Settings"]
        if tab.waitForExistence(timeout: 15) {
            tab.tap()
        } else {
            app.buttons["Settings"].firstMatch.tap()
        }
    }

    /// Scrolls down until `identifier` is there: a List only makes the rows near the screen.
    func scrollDown(to identifier: String) -> Bool {
        for _ in 0..<6 {
            if element(identifier).waitForExistence(timeout: 1) { return true }
            app.swipeUp(velocity: .slow)
        }
        return element(identifier).waitForExistence(timeout: 1)
    }

    func goBack() {
        let back = app.navigationBars.buttons["Settings"]
        if back.exists {
            back.tap()
        } else {
            app.navigationBars.buttons.element(boundBy: 0).tap()
        }
    }

    /// Not for Objective-C, which an XCTestCase method is exposed to: an async method there can't
    /// take a closure that doesn't escape.
    @nonobjc
    func waitForLabel(_ target: XCUIElement, timeout: TimeInterval, _ matches: (String) -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if target.exists, matches(target.label) { return true }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return false
    }

    /// The app asks for speech, microphone, notification and location access at launch; decline
    /// whatever system alert is up, so it doesn't cover the screen.
    func dismissSystemAlerts() {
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
