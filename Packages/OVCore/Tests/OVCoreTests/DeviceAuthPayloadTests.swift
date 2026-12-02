// OpenVision OC - DeviceAuthPayloadTests.swift
// The v3 payload and its signature against Node's golden vectors, and the metadata normalisation
// traps (docs/fork/PLAN.md section 12).

import Foundation
import OVCore
import Testing

struct DeviceAuthPayloadTests {
    @Test("Payloads match Node's byte for byte, and the signatures verify both ways")
    func goldenVectors() throws {
        let vectors = try DeviceAuthVectors.load()
        let identity = try vectors.identity()
        #expect(vectors.cases.map(\.name) == ["section-6", "no-token", "metadata-normalisation"])
        for vector in vectors.cases {
            let payload = DeviceAuthPayload.v3(vector.inputs.fields)
            #expect(Array(payload.utf8) == Array(vector.payload.utf8), "\(vector.name)")
            let nodeSignatureVerifies = DeviceIdentity.isValidSignature(
                vector.signature,
                of: payload,
                publicKey: identity.publicKeyBase64URL
            )
            #expect(nodeSignatureVerifies, "\(vector.name)")
            let ours = try identity.sign(payload)
            let ourSignatureVerifies = DeviceIdentity.isValidSignature(
                ours,
                of: vector.payload,
                publicKey: vectors.publicBase64Url
            )
            #expect(ourSignatureVerifies, "\(vector.name)")
            #if !canImport(CryptoKit)
            // BoringSSL signs deterministically; CryptoKit randomizes, so Apple platforms only verify.
            #expect(ours == vector.signature, "\(vector.name)")
            #endif
        }
    }

    @Test("Section 6's payload, field by field")
    func sectionSixLayout() throws {
        let vectors = try DeviceAuthVectors.load()
        let section6 = try #require(vectors.cases.first { $0.name == "section-6" })
        let parts = DeviceAuthPayload.v3(section6.inputs.fields).split(separator: "|", omittingEmptySubsequences: false)
        #expect(parts == [
            "v3",
            Substring(vectors.deviceId),
            "cli",
            "cli",
            "operator",
            "operator.read,operator.write",
            "1737264000000",
            "test-token",
            "00000000-0000-4000-8000-000000000001",
            "ios",
            "iphone"
        ])
    }

    @Test("No token signs an empty field")
    func noToken() throws {
        let vectors = try DeviceAuthVectors.load()
        let noToken = try #require(vectors.cases.first { $0.name == "no-token" })
        #expect(noToken.inputs.token == nil)
        #expect(DeviceAuthPayload.v3(noToken.inputs.fields).contains("|1737264000000||00000000-"))
    }

    @Test("Platform and family are trimmed, and only ASCII A to Z is lowercased")
    func metadataNormalisation() {
        #expect(DeviceAuthPayload.normalizeMetadata(" iOS\t") == "ios")
        #expect(DeviceAuthPayload.normalizeMetadata("iPhone") == "iphone")
        #expect(DeviceAuthPayload.normalizeMetadata(nil) == "")
        // Compared as scalars: Swift's String equality would also accept a decomposed Ä.
        let normalised = DeviceAuthPayload.normalizeMetadata("\u{C4}iPhone")
        #expect(Array(normalised.unicodeScalars) == Array("\u{C4}iphone".unicodeScalars))
        let decomposed = DeviceAuthPayload.normalizeMetadata("A\u{308}iPhone")
        #expect(Array(decomposed.unicodeScalars) == Array("a\u{308}iphone".unicodeScalars))
    }
}
