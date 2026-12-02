// OpenVision OC - DeviceAuthPayload.swift
// The v3 payload the device key signs on every connect (docs/fork/PLAN.md section 6), and the
// connect params built around it. The gateway rebuilds the same string from the connect params
// and checks the signature, so every byte matters.
// Ported from OpenClawKit's DeviceAuthPayload.swift and the gateway client's device-auth.ts, and
// from its connect-auth.ts, which sends a stored device token as auth.deviceToken (OpenClaw
// 2026.11.3, MIT; see THIRD_PARTY_NOTICES.md).

import Foundation

/// The fields the v3 payload binds.
public struct DeviceAuthFields: Sendable, Equatable {
    /// The client fields that are signed. Platform and family are sent as they are, but signed
    /// normalised.
    public struct Client: Sendable, Equatable {
        public var id: String
        public var mode: String
        public var platform: String?
        public var deviceFamily: String?

        public init(id: String, mode: String, platform: String?, deviceFamily: String?) {
            self.id = id
            self.mode = mode
            self.platform = platform
            self.deviceFamily = deviceFamily
        }
    }

    public var deviceId: String
    public var client: Client
    public var role: String
    public var scopes: [String]
    public var signedAtMs: Int64
    /// `auth.token` if the connect sends one, else `auth.deviceToken`, as the gateway rebuilds
    /// it; signed as "" when there is neither.
    public var token: String?
    public var nonce: String

    public init(
        deviceId: String,
        client: Client,
        role: String,
        scopes: [String],
        signedAtMs: Int64,
        token: String?,
        nonce: String
    ) {
        self.deviceId = deviceId
        self.client = client
        self.role = role
        self.scopes = scopes
        self.signedAtMs = signedAtMs
        self.token = token
        self.nonce = nonce
    }
}

/// Builds the string the device key signs.
public enum DeviceAuthPayload {
    /// `v3|deviceId|clientId|clientMode|role|scopes|signedAtMs|token|nonce|platform|deviceFamily`.
    public static func v3(_ fields: DeviceAuthFields) -> String {
        [
            "v3",
            fields.deviceId,
            fields.client.id,
            fields.client.mode,
            fields.role,
            fields.scopes.joined(separator: ","),
            String(fields.signedAtMs),
            fields.token ?? "",
            fields.nonce,
            normalizeMetadata(fields.client.platform),
            normalizeMetadata(fields.client.deviceFamily)
        ].joined(separator: "|")
    }

    /// Trims whitespace, then lowercases ASCII A to Z and nothing else, as every OpenClaw client
    /// does, so Swift, TypeScript and Kotlin clients sign the same bytes. nil becomes "".
    public static func normalizeMetadata(_ value: String?) -> String {
        guard let value else { return "" }
        var output = String.UnicodeScalarView()
        for scalar in value.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars {
            if (65...90).contains(scalar.value), let lowered = Unicode.Scalar(scalar.value + 32) {
                output.append(lowered)
            } else {
                output.append(scalar)
            }
        }
        return String(output)
    }
}

/// Section 6's fixed connect values for this app.
public enum OperatorClient {
    public static let protocolVersion = 4
    /// `cli`, from the schema's closed lists of client ids and modes.
    public static let clientId = "cli"
    public static let clientMode = "cli"
    /// How the device shows up in `openclaw devices list`.
    public static let displayName = "OpenVision OC"
    public static let platform = "ios"
    public static let deviceFamily = "iPhone"
    public static let role = "operator"
    /// Enough for chat.send, chat.history and subscriptions: no admin, pairing or approvals.
    public static let scopes = ["operator.read", "operator.write"]
    /// The app reads replies only from the chat stream, so the gateway skips the agent copies.
    public static let caps = ["chat-only-assistant-text"]
}

extension ConnectParams {
    /// Section 6's connect params for `identity`, signed for `challenge`.
    ///
    /// `signedAt` is the challenge's own time, as both reference clients send it: the gateway
    /// accepts a signature within 2 minutes of its clock, and the phone's clock may be off.
    ///
    /// The payload signs `gatewayToken`, else `deviceToken`, else an empty token, because the
    /// gateway rebuilds it from `auth.token`, then `auth.deviceToken`. With neither token, no
    /// `auth` is sent.
    ///
    /// - Parameters:
    ///   - gatewayToken: the shared gateway token, sent as `auth.token` only while pairing.
    ///   - deviceToken: the device token from hello-ok, sent as `auth.deviceToken` after pairing,
    ///     where OpenClaw's gateway client sends a stored one (docs/fork/DECISIONS.md 35).
    ///   - appVersion: `client.version`, which the schema requires.
    ///   - timeZone: an IANA zone such as `Asia/Kolkata`, so the agent resolves "tomorrow".
    public static func operatorClient(
        identity: DeviceIdentity,
        challenge: ConnectChallenge,
        gatewayToken: String? = nil,
        deviceToken: String? = nil,
        appVersion: String,
        timeZone: String?
    ) throws(DeviceIdentityError) -> ConnectParams {
        let client = Client(
            id: OperatorClient.clientId,
            displayName: OperatorClient.displayName,
            version: appVersion,
            platform: OperatorClient.platform,
            deviceFamily: OperatorClient.deviceFamily,
            timeZone: timeZone,
            mode: OperatorClient.clientMode
        )
        let fields = DeviceAuthFields(
            deviceId: identity.deviceId,
            client: .init(
                id: client.id,
                mode: client.mode,
                platform: client.platform,
                deviceFamily: client.deviceFamily
            ),
            role: OperatorClient.role,
            scopes: OperatorClient.scopes,
            signedAtMs: challenge.issuedAtMs,
            token: gatewayToken ?? deviceToken,
            nonce: challenge.nonce
        )
        let device = Device(
            id: identity.deviceId,
            publicKey: identity.publicKeyBase64URL,
            signature: try identity.sign(DeviceAuthPayload.v3(fields)),
            signedAt: challenge.issuedAtMs,
            nonce: challenge.nonce
        )
        return ConnectParams(
            minProtocol: OperatorClient.protocolVersion,
            maxProtocol: OperatorClient.protocolVersion,
            client: client,
            role: OperatorClient.role,
            scopes: OperatorClient.scopes,
            caps: OperatorClient.caps,
            device: device,
            auth: gatewayToken == nil && deviceToken == nil
                ? nil
                : ConnectParams.Auth(token: gatewayToken, deviceToken: deviceToken)
        )
    }
}

extension DeviceAuthFields: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        let shownToken = token == nil ? "nil" : "<redacted>"
        return "DeviceAuthFields(deviceId: \(deviceId), role: \(role), signedAtMs: \(signedAtMs), token: \(shownToken))"
    }

    public var debugDescription: String {
        description
    }

    public var customMirror: Mirror {
        Mirror(
            self,
            children: [
                "deviceId": deviceId,
                "client": client,
                "role": role,
                "scopes": scopes,
                "signedAtMs": signedAtMs,
                "token": token == nil ? "nil" : "<redacted>",
                "nonce": nonce
            ],
            displayStyle: .struct
        )
    }
}
