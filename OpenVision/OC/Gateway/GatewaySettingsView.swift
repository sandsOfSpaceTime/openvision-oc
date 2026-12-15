// OpenVision OC - GatewaySettingsView.swift
// Settings > OpenClaw (docs/fork/PLAN.md sections 6 and 10): the Serve URL, Pair, the connection,
// this phone's device id, which secrets are set, the chat session and Forget everything. Secrets
// are only ever "set" or "not set" here. OpenClawSettingsView shows it.

import OVCore
import SwiftUI

struct GatewaySettingsView: View {
    @EnvironmentObject private var settingsManager: SettingsManager
    @ObservedObject private var gateway = GatewayService.shared

    @State private var isPairing = false
    @State private var sessionKey = ""
    @State private var sessionKeyProblem: String?
    @State private var secretToDelete: Secret?
    @State private var isConfirmingForget = false
    @State private var isForgetting = false
    @State private var forgetProblem: String?
    /// Read from the Keychain when the screen opens and after each change, not on every draw.
    @State private var device = DeviceSecrets()

    private let keys = DeviceKeyStore.shared

    private struct DeviceSecrets {
        var shortId: String?
        var key = DeviceKeyStore.Presence.notSet
        var token = DeviceKeyStore.Presence.notSet
        var tokenSaveFailed = false
    }

    private enum Secret: Equatable {
        case deviceKey, deviceToken
        case saved(account: String)
    }

    var body: some View {
        Form {
            connectionSection
            deviceSection
            savedKeysSection
            sessionSection
            forgetSection
        }
        .navigationTitle("OpenClaw")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            gateway.start()
            sessionKey = settingsManager.settings.openClawSessionKey
            refresh()
        }
        .onDisappear(perform: saveSessionKey)
        .onChange(of: gateway.secretsVersion) { refresh() }
        .sheet(isPresented: $isPairing, onDismiss: refresh) {
            PairingView(gateway: gateway)
        }
        .confirmationDialog(
            deleteTitle,
            isPresented: Binding(get: { secretToDelete != nil }, set: { if !$0 { secretToDelete = nil } }),
            titleVisibility: .visible,
            presenting: secretToDelete
        ) { secret in
            Button("Delete", role: .destructive) { delete(secret) }
        } message: { secret in
            Text(deleteMessage(secret))
        }
        .alert("Forget everything?", isPresented: $isConfirmingForget) {
            Button("Forget everything", role: .destructive, action: forgetEverything)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(ForgetEverything.confirmation)
        }
    }

    // MARK: - Sections

    private var connectionSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text("Serve URL")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(gateway.gateway?.canonical ?? "Not set")
                    .textSelection(.enabled)
            }
            row("Status", statusText)
            Button(gateway.isPaired ? "Pair again" : "Pair") { isPairing = true }
                .accessibilityIdentifier("openclaw.pair")
            if gateway.isPaired, !gateway.connectionState.isUsable {
                Button("Try again now") { gateway.retry() }
            }
        } header: {
            Text("Gateway")
        } footer: {
            if device.tokenSaveFailed {
                Text("The phone couldn't save its device token, so you'll have to pair again after a restart.")
            } else {
                Text("Connects only over wss://, with this phone's own device token. "
                     + "Pair again to use another address.")
            }
        }
    }

    private var deviceSection: some View {
        Section {
            row("Device id", device.shortId ?? "None yet")
            secretRow("Device key", device.key, .deviceKey)
            secretRow("Device token", device.token, .deviceToken)
            row("Gateway's shared token", "Never stored")
        } header: {
            Text("This phone")
        } footer: {
            Text("Deleting the device token means pairing again. Deleting the device key also gives "
                 + "this phone a new device id.")
        }
    }

    private var savedKeysSection: some View {
        Section("Other saved keys") {
            ForEach(Self.savedKeys) { key in
                secretRow(
                    key.title,
                    settingsManager.settings[keyPath: key.keyPath].isEmpty ? .notSet : .set,
                    .saved(account: key.id)
                )
            }
        }
    }

    private var sessionSection: some View {
        Section {
            TextField(GatewayClient.defaultSessionKey, text: $sessionKey)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit(saveSessionKey)
            if let sessionKeyProblem {
                Text(sessionKeyProblem)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("Chat session")
        } footer: {
            Text(verbatim: "The conversation on the gateway that this phone uses: agent:<agent>:<name>.")
        }
    }

    private var forgetSection: some View {
        Section {
            Button(role: .destructive) {
                forgetProblem = nil
                if MeetingNotesController.shared.isActive {
                    forgetProblem = "Stop the meeting notes first."
                } else {
                    isConfirmingForget = true
                }
            } label: {
                if isForgetting {
                    ProgressView()
                } else {
                    Text("Forget everything")
                }
            }
            .disabled(isForgetting)
            .accessibilityIdentifier("openclaw.forget")
            if let forgetProblem {
                Text(forgetProblem)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        LabeledContent(title, value: value)
    }

    private func secretRow(_ title: String, _ presence: DeviceKeyStore.Presence, _ secret: Secret) -> some View {
        row(title, Self.text(presence))
            .swipeActions {
                if presence != .notSet {
                    Button("Delete") { secretToDelete = secret }
                        .tint(.red)
                }
            }
            .contextMenu {
                if presence != .notSet {
                    Button("Delete", role: .destructive) { secretToDelete = secret }
                }
            }
    }

    private static func text(_ presence: DeviceKeyStore.Presence) -> String {
        switch presence {
        case .set: return "Set"
        case .notSet: return "Not set"
        case .unknown: return "Unlock the phone to check"
        }
    }

    private var statusText: String {
        if case .waitingForApproval = gateway.state {
            return "Waiting for approval"
        }
        if case .failed(let reason) = gateway.connectionState {
            return reason
        }
        return gateway.isPaired ? gateway.connectionState.description : "Not paired"
    }

    // MARK: - Actions

    private func refresh() {
        // The badge in the backend list reads the Keychain through settings.
        settingsManager.objectWillChange.send()
        device = DeviceSecrets(
            shortId: keys.deviceId.map(ShortDeviceId.of),
            key: keys.keyPresence,
            token: keys.tokenPresence,
            tokenSaveFailed: keys.lastTokenSaveFailed
        )
    }

    private func saveSessionKey() {
        guard let key = ChatSessionKey.normalized(sessionKey) else {
            sessionKeyProblem = "Use the form agent:<agent>:<name>, without spaces."
            return
        }
        sessionKeyProblem = nil
        sessionKey = key
        guard settingsManager.settings.openClawSessionKey != key else { return }
        settingsManager.settings.openClawSessionKey = key
        gateway.settingsChanged()
    }

    private var deleteTitle: String {
        switch secretToDelete {
        case .deviceKey: return "Delete the device key?"
        case .deviceToken: return "Delete the device token?"
        case .saved(let account):
            let title = Self.savedKeys.first { $0.id == account }?.title ?? "key"
            return "Delete the \(title)?"
        case nil: return ""
        }
    }

    private func deleteMessage(_ secret: Secret) -> String {
        switch secret {
        case .deviceKey, .deviceToken:
            return "This phone disconnects until you pair again. The gateway still lists it until you remove it there."
        case .saved:
            return "The app can't use that service until you enter the key again."
        }
    }

    private func delete(_ secret: Secret) {
        switch secret {
        case .deviceKey:
            gateway.deleteSecret(key: true)
        case .deviceToken:
            gateway.deleteSecret(key: false)
        case .saved(let account):
            guard let key = Self.savedKeys.first(where: { $0.id == account }) else { return }
            settingsManager.settings[keyPath: key.keyPath] = ""
            settingsManager.saveNow()
        }
        refresh()
    }

    private func forgetEverything() {
        isForgetting = true
        Task {
            let isComplete = await ForgetEverything.run()
            isForgetting = false
            if !isComplete {
                forgetProblem = "The phone couldn't delete every secret. Unlock it and try again."
            }
            refresh()
        }
    }

    /// One of upstream's secrets.
    private struct SavedKey: Identifiable {
        /// Its account in SettingsSecrets.
        let id: String
        let title: String
        let keyPath: WritableKeyPath<AppSettings, String>
    }

    /// Upstream's secrets. Its gateway token isn't one: this fork never stores that.
    private static let savedKeys: [SavedKey] = SettingsSecrets.fields.compactMap { field in
        titles[field.account].map { SavedKey(id: field.account, title: $0, keyPath: field.keyPath) }
    }

    private static let titles = [
        "geminiAPIKey": "Gemini API key",
        "openAIAPIKey": "OpenAI API key",
        "grokAPIKey": "Grok API key",
        "hermesAPIKey": "Hermes API key",
        "tavilyAPIKey": "Tavily API key",
        "telemetryToken": "Telemetry token",
        "telemetryPassword": "Telemetry password"
    ]
}
