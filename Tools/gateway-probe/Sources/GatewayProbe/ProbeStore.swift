// OpenVision OC - ProbeStore.swift
// The probe's device key and device token, as files in GATEWAY_PROBE_STATE that only the probe's
// user can read (the probe sets umask 077), and the files it leaves there for run.sh: the pairing
// request to approve, the device id, and "ready". The app keeps its token in the Keychain (2.3).

import Foundation
import OVCore

final class ProbeStore: DeviceTokenStore, Sendable {
    private struct StoredToken: Codable {
        let token: String
        let role: String
        let scopes: [String]
    }

    private static let keyFile = "device-key"
    private static let tokenFile = "device-token.json"

    let directory: URL

    init(directory: URL) throws {
        self.directory = directory
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
    }

    /// The device key, made on first use.
    func identity() throws -> DeviceIdentity {
        if let text = read(Self.keyFile) {
            guard let raw = Data(base64Encoded: text) else {
                throw ProbeFailure("the stored device key can't be read")
            }
            return try DeviceIdentity(rawPrivateKey: raw)
        }
        let identity = DeviceIdentity.generate()
        try write(Self.keyFile, identity.rawPrivateKey.base64EncodedString())
        return identity
    }

    var hasDeviceToken: Bool {
        FileManager.default.fileExists(atPath: url(Self.tokenFile).path)
    }

    /// The stored device token, for the recorder to scrub. Never printed.
    var storedTokenValue: String? {
        guard let text = read(Self.tokenFile) else { return nil }
        return try? JSONDecoder().decode(StoredToken.self, from: Data(text.utf8)).token
    }

    func loadDeviceToken() async throws -> DeviceToken? {
        guard let text = read(Self.tokenFile) else { return nil }
        let stored = try JSONDecoder().decode(StoredToken.self, from: Data(text.utf8))
        return DeviceToken(token: stored.token, role: stored.role, scopes: stored.scopes)
    }

    func saveDeviceToken(_ token: DeviceToken) async throws {
        let stored = StoredToken(token: token.token, role: token.role, scopes: token.scopes)
        let data = try JSONEncoder().encode(stored)
        try write(Self.tokenFile, String(bytes: data, encoding: .utf8) ?? "")
    }

    func deleteDeviceToken() async throws {
        if hasDeviceToken {
            try FileManager.default.removeItem(at: url(Self.tokenFile))
        }
    }

    /// Writes a file for run.sh, or for the store itself.
    func write(_ name: String, _ text: String) throws {
        try Data(text.utf8).write(to: url(name), options: .atomic)
    }

    func read(_ name: String) -> String? {
        guard let data = try? Data(contentsOf: url(name)) else { return nil }
        return String(bytes: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func url(_ name: String) -> URL {
        directory.appending(path: name)
    }
}
