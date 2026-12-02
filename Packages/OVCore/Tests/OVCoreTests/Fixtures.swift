// OpenVision OC - Fixtures.swift
// Loads the committed golden vectors and frames from Tests/Vectors by path. That folder belongs to
// no target, so Package.swift declares no resources for it.

import Foundation
import OVCore
import Testing

enum Fixtures {
    /// Tests/Vectors, found from this file's own path.
    static let directory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Vectors", isDirectory: true)

    static func data(_ path: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent(path))
    }

    static func decode<Value: Decodable>(_ type: Value.Type, from path: String) throws -> Value {
        try GatewayJSON.decoder().decode(type, from: data(path))
    }
}

/// device-auth-v3.json, which make-vectors.mjs made with Node's own crypto.
struct DeviceAuthVectors: Decodable {
    struct Case: Decodable {
        let name: String
        let inputs: Inputs
        let payload: String
        let signature: String
    }

    struct Inputs: Decodable {
        let deviceId: String
        let clientId: String
        let clientMode: String
        let role: String
        let scopes: [String]
        let signedAtMs: Int64
        let nonce: String
        let token: String?
        let platform: String
        let deviceFamily: String

        var fields: DeviceAuthFields {
            DeviceAuthFields(
                deviceId: deviceId,
                client: .init(id: clientId, mode: clientMode, platform: platform, deviceFamily: deviceFamily),
                role: role,
                scopes: scopes,
                signedAtMs: signedAtMs,
                token: token,
                nonce: nonce
            )
        }
    }

    let seedSource: String
    let seedHex: String
    let publicHex: String
    let publicSpkiDerHex: String
    let publicBase64Url: String
    let deviceId: String
    let spkiDerSha256: String
    let rfcEmptyMessageSignatureHex: String
    let cases: [Case]

    static func load() throws -> DeviceAuthVectors {
        try Fixtures.decode(DeviceAuthVectors.self, from: "device-auth-v3.json")
    }

    /// The RFC 8032 test key as a device identity.
    func identity() throws -> DeviceIdentity {
        let seed = try #require(Data(hex: seedHex))
        return try DeviceIdentity(rawPrivateKey: seed)
    }
}

extension Data {
    /// The bytes of lowercase or uppercase hex, or nil when it isn't hex.
    init?(hex: String) {
        guard hex.count.isMultiple(of: 2) else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        self.init(bytes)
    }

    /// Lowercase hex.
    var hex: String {
        map { byte in
            let digits = String(byte, radix: 16)
            return byte < 16 ? "0" + digits : digits
        }.joined()
    }
}
