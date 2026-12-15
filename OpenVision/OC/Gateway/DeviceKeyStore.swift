// OpenVision OC - DeviceKeyStore.swift
// This phone's identity at the gateway (docs/fork/PLAN.md section 6): its Ed25519 key and the device
// token the gateway granted it, both in SecretStore. The key is made on first use and kept when the
// token goes, so pairing again keeps the device id. The token is saved with the gateway it came
// from and is only ever given back for that gateway: after a change of the Serve URL the app asks to
// pair, rather than send the token to another host (decision 83).

import Foundation
import OVCore

enum DeviceKeyStoreError: LocalizedError, Equatable {
    /// The Keychain can't be read, as before the phone's first unlock.
    case locked
    case couldNotSave

    var errorDescription: String? {
        switch self {
        case .locked: return "Unlock the phone once, then try again."
        case .couldNotSave: return "The phone couldn't save its pairing."
        }
    }
}

/// Safe from any thread: GatewayClient calls its token store from the client's own tasks.
final class DeviceKeyStore: @unchecked Sendable {
    /// What Settings shows for a secret. Never its value.
    enum Presence: Equatable {
        case set, notSet
        /// The Keychain didn't answer.
        case unknown
    }

    private enum Account {
        static let key = "deviceKey"
        static let token = "deviceToken"
    }

    /// The token's Keychain item.
    private struct SavedToken: Codable {
        let gateway: String
        let token: String
        let role: String
        let scopes: [String]
    }

    private enum PairedGateway {
        case notRead
        case known(String?)
    }

    static let shared = DeviceKeyStore(store: SecretStore(.gateway))

    private let store: SecretStore
    private let lock = NSLock()
    /// The gateway the saved token is for, so that Settings needn't read the Keychain on every draw.
    private var pairedGateway = PairedGateway.notRead
    private var tokenSaveFailed = false

    init(store: SecretStore) {
        self.store = store
    }

    // MARK: - Device key

    /// The device's key, made on first use. Throws rather than make a second key while the first
    /// can't be read: that would be another device, which must be paired again.
    func identity() throws -> DeviceIdentity {
        try lock.withLock {
            switch store.read(Account.key) {
            case .value(let data):
                if let identity = try? DeviceIdentity(rawPrivateKey: data) {
                    return identity
                }
                OCLog.error(.gateway, "The device key is damaged; making a new one")
                return try makeKey()
            case .none:
                return try makeKey()
            case .unreadable:
                throw DeviceKeyStoreError.locked
            }
        }
    }

    /// The device id, if there is a key. Never makes one.
    var deviceId: String? {
        guard case .value(let data) = store.read(Account.key) else { return nil }
        return (try? DeviceIdentity(rawPrivateKey: data))?.deviceId
    }

    var keyPresence: Presence { presence(Account.key) }

    /// Deletes the key, and the token with it: the gateway only takes the token from this key.
    func deleteKey() {
        lock.withLock {
            store.delete(Account.key)
            forgetToken()
        }
    }

    /// Caller holds `lock`.
    private func makeKey() throws -> DeviceIdentity {
        let identity = DeviceIdentity.generate()
        guard store.write(identity.rawPrivateKey, account: Account.key) else {
            throw DeviceKeyStoreError.couldNotSave
        }
        // A token without its key is useless.
        forgetToken()
        OCLog.info(.gateway, "Made this phone's device key")
        return identity
    }

    // MARK: - Device token

    var tokenPresence: Presence { presence(Account.token) }

    /// True when the last token couldn't be saved: the connection works until the app quits, and
    /// then needs pairing again.
    var lastTokenSaveFailed: Bool {
        lock.withLock { tokenSaveFailed }
    }

    /// Whether a token is saved for this gateway. True when the Keychain can't say, so a locked phone
    /// never looks unpaired.
    func isPaired(with gateway: ServeURL) -> Bool {
        lock.withLock {
            switch readPairedGateway() {
            case .known(let known): return known == gateway.canonical
            case .notRead: return true
            }
        }
    }

    /// The saved token's gateway, read once. Still `notRead` when the Keychain can't say. Caller
    /// holds `lock`.
    private func readPairedGateway() -> PairedGateway {
        guard case .notRead = pairedGateway else { return pairedGateway }
        switch store.read(Account.token) {
        case .value(let data):
            pairedGateway = .known((try? JSONDecoder().decode(SavedToken.self, from: data))?.gateway)
        case .none:
            pairedGateway = .known(nil)
        case .unreadable:
            break
        }
        return pairedGateway
    }

    /// The same for an address as saved in settings. False when the address isn't valid.
    func isPaired(withAddress address: String) -> Bool {
        guard let gateway = try? ServeURL(address) else { return false }
        return isPaired(with: gateway)
    }

    /// GatewayClient's token store for one gateway.
    func tokens(for gateway: ServeURL) -> any DeviceTokenStore {
        GatewayTokenStore(keys: self, gateway: gateway.canonical)
    }

    func deleteToken() {
        lock.withLock { forgetToken() }
    }

    fileprivate func loadToken(for gateway: String) throws -> DeviceToken? {
        switch store.read(Account.token) {
        case .value(let data):
            guard let saved = try? JSONDecoder().decode(SavedToken.self, from: data), saved.gateway == gateway else {
                return nil
            }
            return DeviceToken(token: saved.token, role: saved.role, scopes: saved.scopes)
        case .none:
            return nil
        case .unreadable:
            throw DeviceKeyStoreError.locked
        }
    }

    fileprivate func saveToken(_ token: DeviceToken, for gateway: String) throws {
        let saved = SavedToken(gateway: gateway, token: token.token, role: token.role, scopes: token.scopes)
        let data = try JSONEncoder().encode(saved)
        try lock.withLock {
            tokenSaveFailed = !store.write(data, account: Account.token)
            guard !tokenSaveFailed else {
                // GatewayClient carries on without it, so say it here.
                OCLog.error(.gateway, "The device token wasn't saved: pairing is needed after a restart")
                throw DeviceKeyStoreError.couldNotSave
            }
            pairedGateway = .known(gateway)
        }
        OCLog.info(.gateway, "Saved the device token")
    }

    fileprivate func deleteToken(for gateway: String) {
        lock.withLock {
            // Not another gateway's token: the Serve URL may have changed since the client started.
            if case .known(let known?) = readPairedGateway(), known != gateway { return }
            forgetToken()
        }
        OCLog.info(.gateway, "Deleted the device token")
    }

    /// Caller holds `lock`.
    private func forgetToken() {
        pairedGateway = store.delete(Account.token) ? .known(nil) : .notRead
        tokenSaveFailed = false
    }

    private func presence(_ account: String) -> Presence {
        switch store.read(account) {
        case .value: return .set
        case .none: return .notSet
        case .unreadable: return .unknown
        }
    }
}

/// DeviceKeyStore's token for one gateway, behind OVCore's protocol.
private struct GatewayTokenStore: DeviceTokenStore {
    let keys: DeviceKeyStore
    let gateway: String

    func loadDeviceToken() async throws -> DeviceToken? {
        try keys.loadToken(for: gateway)
    }

    func saveDeviceToken(_ token: DeviceToken) async throws {
        try keys.saveToken(token, for: gateway)
    }

    func deleteDeviceToken() async throws {
        keys.deleteToken(for: gateway)
    }
}

/// "3f9a1c20…b7e4": enough to tell devices apart in `openclaw devices list`.
enum ShortDeviceId {
    static func of(_ deviceId: String) -> String {
        guard deviceId.count > 16 else { return deviceId }
        return "\(deviceId.prefix(8))…\(deviceId.suffix(4))"
    }
}
