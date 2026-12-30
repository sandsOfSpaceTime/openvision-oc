// OpenVision OC - PocketModeIntents.swift
// "Start OpenVision" and "Stop OpenVision" for Siri and Shortcuts (docs/fork/PLAN.md section 7). Siri
// needs the app's name in every phrase; Info.plist's INAlternativeAppNames lets "OpenVision" stand for
// "OpenVision OC".

import AppIntents

struct StartPocketModeIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Pocket Mode"
    static let description = IntentDescription("Opens the app and listens for your wake phrase.")
    /// iOS turns a microphone on only for an app on screen, so a locked phone asks you to unlock first.
    static let supportedModes: IntentModes = .foreground(.immediate)

    @MainActor
    func perform() async throws -> some IntentResult {
        PocketModeController.shared.siriAsked(to: .start)
        return .result()
    }
}

struct StopPocketModeIntent: AppIntent {
    static let title: LocalizedStringResource = "Stop Pocket Mode"
    static let description = IntentDescription("Stops listening, without opening the app.")
    static let supportedModes: IntentModes = .background

    @MainActor
    func perform() async throws -> some IntentResult {
        PocketModeController.shared.siriAsked(to: .stop)
        return .result()
    }
}

struct OpenVisionShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartPocketModeIntent(),
            // Siri may take the first one for "open the app"; the last can't be (docs/fork/DECISIONS.md 135).
            phrases: [
                "Start \(.applicationName)", "Start listening with \(.applicationName)",
                "Start Pocket Mode in \(.applicationName)"
            ],
            shortTitle: "Start",
            systemImageName: "ear"
        )
        AppShortcut(
            intent: StopPocketModeIntent(),
            phrases: ["Stop \(.applicationName)", "Stop listening with \(.applicationName)"],
            shortTitle: "Stop",
            systemImageName: "stop.fill"
        )
    }
}
