// OpenVision OC - ForgetEverything.swift
// Settings > OpenClaw > Forget everything (docs/fork/PLAN.md section 10; decision 87): deletes every
// secret and everything personal the app keeps, then shows the first-run screen (D20). Downloaded
// models and the registration with Meta AI stay. The gateway keeps its record of this phone until
// you remove the device there.

import Foundation

@MainActor
enum ForgetEverything {
    /// What the confirmation lists.
    static let deleted = [
        "this phone's OpenClaw pairing: its device key and device token",
        "saved API keys and sign-ins",
        "chats, meetings, documents, notes and remembered faces",
        "settings and the diagnostics log"
    ]
    static let kept = [
        "downloaded voice and AI models",
        "the glasses' registration in the Meta AI app"
    ]
    static let onTheGateway = "Then remove this phone on the VPS: openclaw devices remove"

    static var confirmation: String {
        "Deletes \(deleted.joined(separator: "; ")).\n\n"
            + "Keeps \(kept.joined(separator: " and ")).\n\n"
            + "\(onTheGateway)."
    }

    static let onboardingKey = "hasCompletedOnboarding"

    /// Returns whether the Keychain deleted everything. Meeting notes must be stopped first: a
    /// meeting still running would be saved again.
    static func run() async -> Bool {
        OCLog.info(.app, "Forgetting everything")

        // Before the settings go, and so that nothing more is said or heard.
        PocketModeController.shared.forget()

        // The connection first, so nothing new arrives or is saved meanwhile.
        await GatewayService.shared.forget()
        GatewayChat.shared.clear()

        // Types that keep secrets in memory drop theirs before the Keychain is emptied.
        let settings = SettingsManager.shared
        var providers = [ChatGPTSubscription.provider, GrokService.provider]
        if let hermes = HermesDashboard.base(from: settings.settings.hermesDashboardURL) {
            providers.append(HermesDashboard.provider(base: hermes))
        }
        providers.forEach(OAuthTokenStore.shared.signOut)
        settings.resetToDefaults()
        let isKeychainEmpty = SecretStore.forgetEverything()

        forgetHistory()

        OCLog.store.clear()
        removeExports()
        guard isKeychainEmpty else {
            // Stay on the settings screen, which says so.
            OCLog.error(.app, "Forget everything left secrets in the Keychain")
            return false
        }
        // OpenVisionApp watches this and shows the first-run screen.
        UserDefaults.standard.set(false, forKey: onboardingKey)
        OCLog.info(.app, "Forgot everything")
        return true
    }

    private static func forgetHistory() {
        ConversationManager.shared.deleteAllConversations()
        ConversationContext.shared.clear()
        DocumentFocus.shared.deactivate()
        for meeting in MeetingStore.shared.meetings {
            MeetingStore.shared.delete(id: meeting.id)
        }
        for document in DocumentStore.shared.documents() {
            DocumentStore.shared.remove(id: document.id)
        }
        for face in FaceRecognitionService.shared.knownFaces {
            _ = FaceRecognitionService.shared.forgetFace(name: face.name)
        }
        // ContextualNoteStore's notes; it has no call to delete them all.
        UserDefaults.standard.removeObject(forKey: "contextualNotes")
    }

    /// Diagnostics exports left in the temporary folder.
    private static func removeExports() {
        let folder = FileManager.default.temporaryDirectory
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.lastPathComponent.hasPrefix("OpenVisionOC-diagnostics-") {
            try? FileManager.default.removeItem(at: file)
        }
    }
}
