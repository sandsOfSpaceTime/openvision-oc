// OpenVision OC - ConnectTests.swift
// The connect params as the gateway receives them (docs/fork/PLAN.md section 6, with the device
// token in auth.deviceToken: docs/fork/DECISIONS.md 35), checked the way the gateway checks them.
// The check is ported from OpenClaw 2026.11.3,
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

    private static func makeParams(
        _ identity: DeviceIdentity,
        gatewayToken: String? = nil,
        deviceToken: String? = nil
    ) throws -> ConnectParams {
        try ConnectParams.operatorClient(
            identity: identity,
            challenge: challenge,
            gatewayToken: gatewayToken,
            deviceToken: deviceToken,
            appVersion: "0.0.0-test",
            timeZone: "Asia/Kolkata"
        )
    }

    private static func connect(
        _ identity: DeviceIdentity,
        gatewayToken: String? = nil,
        deviceToken: String? = nil
    ) throws -> JSONValue {
        let params = try makeParams(identity, gatewayToken: gatewayToken, deviceToken: deviceToken)
        return try JSONValue.parse(GatewayJSON.encoder().encode(params))
    }

    @Test("Connect params carry section 6's values, only schema keys, and no nulls")
    func sectionSixValues() throws {
        let identity = try DeviceAuthVectors.load().identity()
        let json = try Self.connect(identity, deviceToken: "test-device-token")
        #expect(json.keys == ["minProtocol", "maxProtocol", "client", "role", "scopes", "caps", "device", "auth"])
        #expect(!json.containsNull)
        #expect(json["minProtocol"] == .number(4))
        #expect(json["maxProtocol"] == .number(4))
        #expect(json["role"] == .string("operator"))
        #expect(json["scopes"]?.strings == ["operator.read", "operator.write"])
        #expect(json["caps"]?.strings == ["chat-only-assistant-text"])
        #expect(json["auth"] == .object(["deviceToken": .string("test-device-token")]))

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

    @Test("Pairing sends the gateway token in auth.token; after pairing the device token goes in auth.deviceToken")
    func tokenPlacement() throws {
        let vectors = try DeviceAuthVectors.load()
        let sectionSix = try #require(vectors.cases.first { $0.name == "section-6" })
        let pairing = try Self.connect(vectors.identity(), gatewayToken: "test-token")
        let paired = try Self.connect(vectors.identity(), deviceToken: "test-token")
        #expect(pairing["auth"] == .object(["token": .string("test-token")]))
        #expect(paired["auth"] == .object(["deviceToken": .string("test-token")]))
        // Either way the payload signs the same token, so both connects match the section 6 vector.
        for json in [pairing, paired] {
            let rebuilt = try Self.gatewayPayload(from: json)
            let signature = try #require(json["device"]?["signature"]?.string)
            #expect(rebuilt == sectionSix.payload)
            #expect(DeviceIdentity.isValidSignature(signature, of: rebuilt, publicKey: vectors.publicBase64Url))
            #if !canImport(CryptoKit)
            #expect(signature == sectionSix.signature)
            #endif
        }
    }

    @Test("Without a token, connect sends no auth, and the payload signs an empty token")
    func noToken() throws {
        let vectors = try DeviceAuthVectors.load()
        let json = try Self.connect(vectors.identity())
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
        arguments: [
            ("test-token", nil),
            (nil, "test-device-token"),
            ("test-token", "test-device-token"),
            (nil, nil)
        ] as [(String?, String?)]
    )
    func gatewayCheckAccepts(gatewayToken: String?, deviceToken: String?) throws {
        let json = try Self.connect(DeviceIdentity.generate(), gatewayToken: gatewayToken, deviceToken: deviceToken)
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
        let json = try Self.connect(identity, deviceToken: "test-device-token")
        let signature = try #require(json["device"]?["signature"]?.string)
        let rebuilt = try Self.gatewayPayload(from: json)
        let changed = [
            rebuilt.replacingOccurrences(of: Self.challenge.nonce, with: "00000000-0000-4000-8000-000000000002"),
            rebuilt.replacingOccurrences(of: "|test-device-token|", with: "|other-token|"),
            rebuilt.replacingOccurrences(of: "|ios|iphone", with: "|ios|ipad")
        ]
        for payload in changed {
            #expect(payload != rebuilt)
            #expect(!DeviceIdentity.isValidSignature(signature, of: payload, publicKey: identity.publicKeyBase64URL))
        }
    }

    @Test("Types holding a token print it as <redacted>, on their own and inside the connect params")
    func tokensRedacted() throws {
        let identity = DeviceIdentity.generate()
        let auth = ConnectParams.Auth(token: "test-token", deviceToken: "test-device-token")
        let params = try Self.makeParams(identity, gatewayToken: "test-token", deviceToken: "test-device-token")
        let fields = DeviceAuthFields(
            deviceId: identity.deviceId,
            client: .init(id: "cli", mode: "cli", platform: "ios", deviceFamily: "iPhone"),
            role: "operator",
            scopes: ["operator.read"],
            signedAtMs: 1,
            token: "test-token",
            nonce: Self.challenge.nonce
        )
        let frame = try Fixtures.decode(ResponseFrame<HelloOk>.self, from: "frames/hello-ok.json")
        let helloAuth = try #require(frame.payload?.auth)
        let values: [Any] = [auth, params, fields, helloAuth]
        for value in values {
            var dumped = ""
            dump(value, to: &dumped)
            for output in ["\(value)", String(reflecting: value), dumped] {
                #expect(!output.contains("test-token"))
                #expect(!output.contains("test-device-token"))
                #expect(output.contains("<redacted>"))
            }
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
