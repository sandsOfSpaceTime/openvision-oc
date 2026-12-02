// OpenVision OC - DeviceIdentityTests.swift
// The device key against Node's golden vectors (docs/fork/PLAN.md section 12: signing vectors and
// encoding traps), and the rule that printing an identity never shows its private key.

import Foundation
import OVCore
import Testing

struct DeviceIdentityTests {
    @Test("The RFC 8032 key gives Node's public key, base64url and device id")
    func matchesNode() throws {
        let vectors = try DeviceAuthVectors.load()
        #expect(vectors.seedSource.hasPrefix("RFC 8032 section 7.1, TEST 1"))
        let identity = try vectors.identity()
        #expect(identity.rawPublicKey.hex == vectors.publicHex)
        #expect(identity.publicKeyBase64URL == vectors.publicBase64Url)
        #expect(identity.deviceId == vectors.deviceId)
    }

    @Test("The device id hashes the raw 32-byte public key, not its DER form")
    func deviceIdHashesRawKey() throws {
        let vectors = try DeviceAuthVectors.load()
        let identity = try vectors.identity()
        let der = try #require(Data(hex: vectors.publicSpkiDerHex))
        #expect(der.count == 44)
        #expect(der.suffix(32) == identity.rawPublicKey)
        #expect(identity.rawPublicKey.count == 32)
        #expect(identity.deviceId == Digests.sha256Hex(identity.rawPublicKey))
        #expect(Digests.sha256Hex(der) == vectors.spkiDerSha256)
        #expect(identity.deviceId != vectors.spkiDerSha256)
    }

    @Test("Base64url has no padding and no '+' or '/'")
    func base64URLAlphabet() throws {
        let identity = try DeviceAuthVectors.load().identity()
        let key = identity.publicKeyBase64URL
        #expect(key.count == 43)
        #expect(!key.contains { "=+/".contains($0) })
        let signature = try identity.sign("payload")
        #expect(signature.count == 86)
        #expect(!signature.contains { "=+/".contains($0) })
    }

    @Test("RFC 8032's empty-message signature verifies, and on Linux ours matches it byte for byte")
    func rfcSignature() throws {
        let vectors = try DeviceAuthVectors.load()
        let identity = try vectors.identity()
        let expected = Base64URL.encode(try #require(Data(hex: vectors.rfcEmptyMessageSignatureHex)))
        #expect(DeviceIdentity.isValidSignature(expected, of: "", publicKey: identity.publicKeyBase64URL))
        let ours = try identity.sign("")
        #expect(DeviceIdentity.isValidSignature(ours, of: "", publicKey: identity.publicKeyBase64URL))
        #if !canImport(CryptoKit)
        // BoringSSL signs deterministically; CryptoKit randomizes, so Apple platforms only verify.
        #expect(ours == expected)
        #endif
    }

    @Test("A generated key survives a round trip through its raw bytes")
    func generateAndImport() throws {
        let identity = DeviceIdentity.generate()
        #expect(identity.rawPrivateKey.count == 32)
        let restored = try DeviceIdentity(rawPrivateKey: identity.rawPrivateKey)
        #expect(restored.rawPublicKey == identity.rawPublicKey)
        #expect(restored.deviceId == identity.deviceId)
        #expect(identity.deviceId.count == 64)
        #expect(identity.deviceId.allSatisfy { "0123456789abcdef".contains($0) })
        #expect(DeviceIdentity.generate().deviceId != identity.deviceId)
        let signature = try restored.sign("hello")
        #expect(DeviceIdentity.isValidSignature(signature, of: "hello", publicKey: identity.publicKeyBase64URL))
        #expect(!DeviceIdentity.isValidSignature(signature, of: "hello!", publicKey: identity.publicKeyBase64URL))
    }

    @Test("A private key that isn't 32 bytes is refused", arguments: [0, 31, 33, 64])
    func wrongLength(count: Int) {
        #expect(throws: DeviceIdentityError.wrongKeyLength(count)) {
            try DeviceIdentity(rawPrivateKey: Data(repeating: 7, count: count))
        }
    }

    @Test("Printing an identity shows its device id and never its private key")
    func noPrivateKeyInLogs() throws {
        let identity = DeviceIdentity.generate()
        var dumped = ""
        dump(identity, to: &dumped)
        let outputs = ["\(identity)", String(describing: identity), String(reflecting: identity), dumped]
        let privateKeyForms = [
            identity.rawPrivateKey.hex,
            identity.rawPrivateKey.hex.uppercased(),
            identity.rawPrivateKey.base64EncodedString(),
            Base64URL.encode(identity.rawPrivateKey)
        ]
        for output in outputs {
            #expect(output.contains(identity.deviceId))
            for form in privateKeyForms {
                #expect(!output.contains(form))
            }
        }
        let mirror = Mirror(reflecting: identity)
        #expect(mirror.children.count == 1)
        #expect(mirror.children.first?.label == "deviceId")
    }
}
