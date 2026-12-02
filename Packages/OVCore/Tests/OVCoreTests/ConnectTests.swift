// OpenVision OC - ConnectTests.swift
// The connect params as the gateway receives them (docs/fork/PLAN.md section 6), checked the way
// the gateway checks them. The check is ported from OpenClaw 2026.11.3,
// src/gateway/server/ws-connection/handshake-auth-helpers.ts and connect-device-proof.ts (MIT; see
// THIRD_PARTY_NOTICES.md).

import Foundation
import OVCore
import Testing

struct ConnectTests {
    private static let challenge = ConnectChallenge(
        nonce: "00000000-0000-4000-8000-000000000001",
        issuedAtMs: 1_737_264_000_000
    )

    private static func connect(_ identity: DeviceIdentity, token: String?) throws -> JSONValue {
        let params = try ConnectParams.operatorClient(
            identity: identity,
            challenge: challenge,
            token: token,
            appVersion: "0.0.0-test",
            timeZone: "Asia/Kolkata"
        )
        return try JSONValue.parse(GatewayJSON.encoder().encode(params))
    }

    @Test("Connect params carry section 6's values, only schema keys, and no nulls")
    func sectionSixValues() throws {
        let identity = try DeviceAuthVectors.load().identity()
        let json = try Self.connect(identity, token: "test-token")
        #expect(json.keys == ["minProtocol", "maxProtocol", "client", "role", "scopes", "caps", "device", "auth"])
        #expect(!json.containsNull)
        #expect(json["minProtocol"] == .number(4))
        #expect(json["maxProtocol"] == .number(4))
        #expect(json["role"] == .string("operator"))
        #expect(json["scopes"]?.strings == ["operator.read", "operator.write"])
        #expect(json["caps"]?.strings == ["chat-only-assistant-text"])
        #expect(json["auth"] == .object(["token": .string("test-token")]))

        let client = try #require(json["client"])
        #expect(client.keys == ["id", "displayName", "version", "platform", "deviceFamily", "timeZone", "mode"])
        #expect(client["id"] == .string("cli"))
        #expect(client["mode"] == .string("cli"))
        #expect(client["displayName"] == .string("OpenVision OC"))
        #expect(client["version"] == .string("0.0.0-test"))
        #expect(client["platform"] == .string("ios"))
        // Sent as it is: only the signed payload is lowercased.
        #expect(client["deviceFamily"] == .string("iPhone"))
        #expect(client["timeZone"] == .string("Asia/Kolkata"))

        let device = try #require(json["device"])
        #expect(device.keys == ["id", "publicKey", "signature", "signedAt", "nonce"])
        #expect(device["id"] == .string(identity.deviceId))
        #expect(device["publicKey"] == .string(identity.publicKeyBase64URL))
        #expect(device["signedAt"] == .number(1_737_264_000_000))
        #expect(device["nonce"] == .string(Self.challenge.nonce))
    }

    @Test("Without a token, connect sends no auth, and the payload signs an empty token")
    func noToken() throws {
        let vectors = try DeviceAuthVectors.load()
        let json = try Self.connect(vectors.identity(), token: nil)
        #expect(json["auth"] == nil)
        #expect(!json.containsNull)
        #if !canImport(CryptoKit)
        // The no-token vector has the same challenge, so BoringSSL's signature must match Node's.
        let noToken = try #require(vectors.cases.first { $0.name == "no-token" })
        #expect(json["device"]?["signature"] == .string(noToken.signature))
        #endif
    }

    @Test(
        "The gateway's own check accepts the connect: payload rebuilt from the JSON, signature, id, nonce, time",
        arguments: ["test-token", nil] as [String?]
    )
    func gatewayCheckAccepts(token: String?) throws {
        let json = try Self.connect(DeviceIdentity.generate(), token: token)
        let device = try #require(json["device"])
        let publicKey = try #require(device["publicKey"]?.string)
        let signature = try #require(device["signature"]?.string)
        let rebuilt = try Self.gatewayPayload(from: json)
        #expect(DeviceIdentity.isValidSignature(signature, of: rebuilt, publicKey: publicKey))
        let rawKey = try #require(Base64URL.decode(publicKey))
        #expect(rawKey.count == 32)
        #expect(device["id"]?.string == Digests.sha256Hex(rawKey))
        #expect(device["nonce"]?.string == Self.challenge.nonce)
        #expect(device["signedAt"]?.number == Double(Self.challenge.issuedAtMs))
    }

    @Test("The gateway's check fails for another nonce, token or client")
    func gatewayCheckRejectsChanges() throws {
        let identity = DeviceIdentity.generate()
        let json = try Self.connect(identity, token: "test-token")
        let signature = try #require(json["device"]?["signature"]?.string)
        let rebuilt = try Self.gatewayPayload(from: json)
        let changed = [
            rebuilt.replacingOccurrences(of: Self.challenge.nonce, with: "00000000-0000-4000-8000-000000000002"),
            rebuilt.replacingOccurrences(of: "|test-token|", with: "|other-token|"),
            rebuilt.replacingOccurrences(of: "|ios|iphone", with: "|ios|ipad")
        ]
        for payload in changed {
            #expect(payload != rebuilt)
            #expect(!DeviceIdentity.isValidSignature(signature, of: payload, publicKey: identity.publicKeyBase64URL))
        }
    }

    @Test("Types holding a token print it as <redacted>")
    func tokensRedacted() throws {
        let auth = ConnectParams.Auth(token: "test-token")
        let frame = try Fixtures.decode(ResponseFrame<HelloOk>.self, from: "frames/hello-ok.json")
        let helloAuth = try #require(frame.payload?.auth)
        var dumpedAuth = ""
        dump(auth, to: &dumpedAuth)
        var dumpedHello = ""
        dump(helloAuth, to: &dumpedHello)
        for output in ["\(auth)", String(reflecting: auth), dumpedAuth] {
            #expect(!output.contains("test-token"))
            #expect(output.contains("<redacted>"))
        }
        for output in ["\(helloAuth)", String(reflecting: helloAuth), dumpedHello] {
            #expect(!output.contains("test-device-token"))
            #expect(output.contains("<redacted>"))
        }
    }

    /// The payload as the gateway rebuilds it from the connect JSON alone: its token is
    /// `auth.token`, else `auth.deviceToken`, else `auth.bootstrapToken`.
    private static func gatewayPayload(from json: JSONValue) throws -> String {
        let device = try #require(json["device"])
        let client = try #require(json["client"])
        let auth = json["auth"]
        let token = auth?["token"]?.string ?? auth?["deviceToken"]?.string ?? auth?["bootstrapToken"]?.string
        let signedAt = try #require(device["signedAt"]?.number)
        let fields = DeviceAuthFields(
            deviceId: try #require(device["id"]?.string),
            client: .init(
                id: try #require(client["id"]?.string),
                mode: try #require(client["mode"]?.string),
                platform: client["platform"]?.string,
                deviceFamily: client["deviceFamily"]?.string
            ),
            role: try #require(json["role"]?.string),
            scopes: try #require(json["scopes"]?.strings),
            signedAtMs: Int64(signedAt),
            token: token,
            nonce: try #require(device["nonce"]?.string)
        )
        return DeviceAuthPayload.v3(fields)
    }
}
