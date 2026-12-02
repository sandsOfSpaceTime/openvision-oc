// OpenVision OC - DeviceIdentity.swift
// The device's Ed25519 key (docs/fork/PLAN.md section 6). The gateway knows the device by the
// lowercase hex SHA-256 of its raw 32-byte public key and checks its signature on every connect.
// Ported from OpenClawKit's DeviceIdentity.swift (OpenClaw 2026.11.3, MIT; see
// THIRD_PARTY_NOTICES.md).

import Crypto
import Foundation

/// Why a key was refused or a signature couldn't be made.
public enum DeviceIdentityError: Error, Equatable, Sendable {
    /// An Ed25519 private key (its seed) is exactly 32 bytes; this many came.
    case wrongKeyLength(Int)
    /// The crypto library refused the key or couldn't sign.
    case cryptoFailure
}

/// An Ed25519 device key and the identity the gateway derives from it.
///
/// Printing one, through string interpolation, a debugger or `dump`, shows only the device id,
/// so the private key can't reach a log by accident. Store `rawPrivateKey` only through
/// SecretStore (session 2.2).
public struct DeviceIdentity: Sendable {
    /// The 32-byte private key (its seed). Never log it.
    public let rawPrivateKey: Data
    /// The raw 32-byte public key, not its DER form.
    public let rawPublicKey: Data
    /// Lowercase hex SHA-256 of `rawPublicKey`: the gateway's id for this device.
    public let deviceId: String

    /// A new random key.
    public static func generate() -> DeviceIdentity {
        let key = Curve25519.Signing.PrivateKey()
        return DeviceIdentity(
            rawPrivateKey: key.rawRepresentation,
            rawPublicKey: key.publicKey.rawRepresentation
        )
    }

    /// The key whose 32-byte seed is `rawPrivateKey`, as a stored identity gives it back.
    public init(rawPrivateKey: Data) throws(DeviceIdentityError) {
        guard rawPrivateKey.count == 32 else { throw .wrongKeyLength(rawPrivateKey.count) }
        guard let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: rawPrivateKey) else {
            throw .cryptoFailure
        }
        self.init(rawPrivateKey: Data(rawPrivateKey), rawPublicKey: key.publicKey.rawRepresentation)
    }

    private init(rawPrivateKey: Data, rawPublicKey: Data) {
        self.rawPrivateKey = rawPrivateKey
        self.rawPublicKey = rawPublicKey
        deviceId = Digests.sha256Hex(rawPublicKey)
    }

    /// The public key as base64url without padding, as `device.publicKey` carries it.
    public var publicKeyBase64URL: String {
        Base64URL.encode(rawPublicKey)
    }

    /// Signs the UTF-8 bytes of `payload` and returns the signature as base64url without padding.
    ///
    /// On Apple platforms swift-crypto uses CryptoKit, which randomizes Ed25519 signatures, so the
    /// same payload signs differently each time; every one of them verifies. On Linux BoringSSL
    /// signs deterministically, which is what the golden-vector tests compare byte for byte.
    public func sign(_ payload: String) throws(DeviceIdentityError) -> String {
        do {
            let key = try Curve25519.Signing.PrivateKey(rawRepresentation: rawPrivateKey)
            let signature = try key.signature(for: Data(payload.utf8))
            return Base64URL.encode(signature)
        } catch {
            throw .cryptoFailure
        }
    }

    /// Whether `signature` is `publicKey`'s Ed25519 signature of the UTF-8 bytes of `payload`,
    /// both base64url as the connect params carry them. This is the gateway's check.
    public static func isValidSignature(_ signature: String, of payload: String, publicKey: String) -> Bool {
        guard let keyBytes = Base64URL.decode(publicKey),
              let signatureBytes = Base64URL.decode(signature),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyBytes)
        else { return false }
        return key.isValidSignature(signatureBytes, for: Data(payload.utf8))
    }
}

extension DeviceIdentity: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        "DeviceIdentity(deviceId: \(deviceId))"
    }

    public var debugDescription: String {
        description
    }

    public var customMirror: Mirror {
        Mirror(self, children: ["deviceId": deviceId], displayStyle: .struct)
    }
}
