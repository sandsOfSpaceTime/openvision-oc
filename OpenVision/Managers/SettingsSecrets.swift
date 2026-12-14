// OpenVision - SettingsSecrets.swift
// API keys and tokens from AppSettings, kept in the Keychain instead of settings.json.
//
// AppSettings still holds them in memory, so the views and services read and write them as before.
// Only persistence changes: SettingsManager writes them here and saves settings.json with those
// fields blank. A settings.json from an older build still has them in plain text; loading it
// moves them here and the next save blanks them in the file.

import Foundation

enum SettingsSecrets {

    /// Every secret field, by its Keychain account.
    static let fields: [(account: String, keyPath: WritableKeyPath<AppSettings, String>)] = [
        ("openClawAuthToken", \.openClawAuthToken),
        ("geminiAPIKey", \.geminiAPIKey),
        ("openAIAPIKey", \.openAIAPIKey),
        ("grokAPIKey", \.grokAPIKey),
        ("hermesAPIKey", \.hermesAPIKey),
        ("tavilyAPIKey", \.tavilyAPIKey),
        ("telemetryToken", \.telemetryToken),
        ("telemetryPassword", \.telemetryPassword),
    ]

    /// What the Keychain said about one account: a value, nothing stored, or no answer (it can't
    /// be read before the phone's first unlock).
    enum Stored: Equatable {
        case value(String)
        case none
        case unreadable
    }

    /// The settings to use after loading: a value still in the file (an older build's) wins, since
    /// it's what the user last set; otherwise the Keychain's. Also returns the accounts that
    /// couldn't be read, which mustn't be overwritten or deleted until they can.
    static func merge(file: AppSettings, keychain: [String: Stored]) -> (settings: AppSettings, unreadable: Set<String>) {
        var settings = file
        var unreadable: Set<String> = []
        for (account, keyPath) in fields where file[keyPath: keyPath].isEmpty {
            switch keychain[account] ?? .none {
            case .value(let value): settings[keyPath: keyPath] = value
            case .none: break
            case .unreadable: unreadable.insert(account)
            }
        }
        return (settings, unreadable)
    }

    /// The settings as written to settings.json: secrets blank, except any whose Keychain write
    /// failed, which stay in the file rather than be lost.
    static func forFile(_ settings: AppSettings, keepInFile: Set<String>) -> AppSettings {
        var stripped = settings
        for (account, keyPath) in fields where !keepInFile.contains(account) {
            stripped[keyPath: keyPath] = ""
        }
        return stripped
    }

    // MARK: - Keychain

    /// OpenVision OC: SecretStore is the only Keychain code (decision 82). Pasted API keys are now
    /// "this device only" too, so they no longer travel in a backup.
    private static let store = SecretStore(.settings)

    static func read(_ account: String) -> Stored {
        switch store.read(account) {
        case .value(let data):
            guard let value = String(data: data, encoding: .utf8), !value.isEmpty else { return .none }
            return .value(value)
        case .none:
            return .none
        case .unreadable:
            return .unreadable
        }
    }

    /// Store `value`, or delete the item when it's empty. Returns whether the Keychain took it.
    @discardableResult
    static func write(_ value: String, account: String) -> Bool {
        value.isEmpty ? store.delete(account) : store.write(Data(value.utf8), account: account)
    }
}
