// OpenVision OC - SecretStore.swift
// The only code that touches the Keychain (docs/fork/PLAN.md section 10; decision 82). Every item is
// kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly: readable with the phone locked in a pocket, and
// never in a backup or on another phone. It holds the gateway's device key and token, upstream's
// pasted API keys (SettingsSecrets) and its subscription sign-ins (OAuthTokenStore). Logs name an
// account and a status, never a value.

import Foundation
import Security

struct SecretStore: Sendable {
    /// What each Keychain service holds. `settings` and `oauth` keep upstream's service names, so
    /// items saved by earlier builds are still found.
    enum Area: String, CaseIterable, Sendable {
        case gateway, settings, oauth

        var service: String {
            (Bundle.main.bundleIdentifier ?? "openvision") + "." + rawValue
        }
    }

    /// What the Keychain said about one account.
    enum Stored: Equatable, Sendable {
        case value(Data)
        case none
        /// No answer, with the status: before the phone's first unlock, for one. Never take this
        /// for "nothing stored".
        case unreadable(OSStatus)
    }

    /// The class of every item.
    static let accessibility = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String

    let service: String
    /// Nil outside the tests.
    private let refusal: (@Sendable () -> OSStatus?)?

    init(_ area: Area) {
        self.init(service: area.service)
    }

    /// For tests, which use a service of their own. While `refusal` gives a status, reads and
    /// writes fail with it, as they do on a phone that hasn't been unlocked since it started.
    init(service: String, refusal: (@Sendable () -> OSStatus?)? = nil) {
        self.service = service
        self.refusal = refusal
    }

    // MARK: - One item

    func read(_ account: String) -> Stored {
        var query = query(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = refusal?() ?? SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else { return .none }
            return .value(data)
        case errSecItemNotFound:
            return .none
        default:
            OCLog.error(.app, "Keychain read of \(account, privacy: .private) failed: \(status)")
            return .unreadable(status)
        }
    }

    /// Stores `value`, replacing what was there. Returns whether the Keychain took it.
    @discardableResult
    func write(_ value: Data, account: String) -> Bool {
        // Update in place, and add only when there's nothing to update: delete-then-add would leave
        // no item at all if the add failed. The class goes in both, so an update fixes an old one.
        let attributes: [String: Any] = [
            kSecValueData as String: value,
            kSecAttrAccessible as String: Self.accessibility
        ]
        var status = refusal?() ?? SecItemUpdate(query(account) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query(account).merging(attributes) { $1 } as CFDictionary, nil)
        }
        if status != errSecSuccess {
            OCLog.error(.app, "Keychain save of \(account, privacy: .private) failed: \(status)")
        }
        return status == errSecSuccess
    }

    /// Returns whether the item is gone, which includes that it was never there.
    @discardableResult
    func delete(_ account: String) -> Bool {
        removed(SecItemDelete(query(account) as CFDictionary))
    }

    // MARK: - Every item

    /// Deletes everything in this service.
    @discardableResult
    func deleteAll() -> Bool {
        removed(SecItemDelete(query(nil) as CFDictionary))
    }

    /// Each account and its accessibility class. No values.
    func accessibilityByAccount() -> [String: String] {
        var query = query(nil)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let items = result as? [[String: Any]]
        else { return [:] }
        var classes: [String: String] = [:]
        for item in items {
            guard let account = item[kSecAttrAccount as String] as? String else { continue }
            classes[account] = item[kSecAttrAccessible as String] as? String ?? ""
        }
        return classes
    }

    /// Moves this service's items from the class upstream gave pasted API keys, which travels in
    /// backups, to this fork's. Finds nothing once that's done.
    func tightenAccessibility() {
        var query = query(nil)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock as String
        let attributes = [kSecAttrAccessible as String: Self.accessibility]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status != errSecSuccess, status != errSecItemNotFound {
            OCLog.error(.app, "Keychain items kept their old class: \(status)")
        }
    }

    // MARK: - The whole app

    /// Run at launch.
    static func tightenAll() {
        for area in Area.allCases {
            SecretStore(area).tightenAccessibility()
        }
    }

    /// Deletes every secret the app keeps. ForgetEverything calls it, after the types that cache
    /// secrets in memory have dropped them.
    @discardableResult
    static func forgetEverything() -> Bool {
        // Not allSatisfy: it would stop at the first area that fails.
        Area.allCases.map { SecretStore($0).deleteAll() }.allSatisfy { $0 }
    }

    // MARK: - Internals

    private func removed(_ status: OSStatus) -> Bool {
        if status == errSecSuccess || status == errSecItemNotFound {
            return true
        }
        OCLog.error(.app, "Keychain delete failed: \(status)")
        return false
    }

    private func query(_ account: String?) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service
        ]
        if let account {
            query[kSecAttrAccount as String] = account
        }
        return query
    }
}

extension SecretStore.Stored: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String {
        switch self {
        case .value: return "value(<redacted>)"
        case .none: return "none"
        case .unreadable(let status): return "unreadable(\(status))"
        }
    }

    var debugDescription: String { description }

    var customMirror: Mirror {
        Mirror(self, children: ["stored": description], displayStyle: .enum)
    }
}
