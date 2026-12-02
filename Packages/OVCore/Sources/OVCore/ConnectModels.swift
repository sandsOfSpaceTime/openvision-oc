// OpenVision OC - ConnectModels.swift
// The connect handshake on the wire, protocol v4 (docs/fork/PLAN.md section 6): the gateway's
// connect.challenge, the client's connect params and the gateway's hello-ok. Field names and
// shapes follow OpenClaw 2026.11.3, packages/gateway-protocol/src/schema/frames.ts (MIT; see
// THIRD_PARTY_NOTICES.md). Types that hold a token print it as <redacted>.

import Foundation

/// The `connect.challenge` event's payload. Sign its nonce, and send its time as `signedAt`.
public struct ConnectChallenge: Codable, Sendable, Equatable {
    public let nonce: String
    /// The gateway's clock when it sent the challenge (`ts`), in Unix milliseconds.
    public let issuedAtMs: Int64

    public init(nonce: String, issuedAtMs: Int64) {
        self.nonce = nonce
        self.issuedAtMs = issuedAtMs
    }

    private enum CodingKeys: String, CodingKey {
        case nonce
        case issuedAtMs = "ts"
    }
}

/// The `connect` request's params. The gateway's schema is closed, so only these keys are sent,
/// and a nil field is left out rather than sent as null.
public struct ConnectParams: Encodable, Sendable, Equatable {
    /// Who the client is. `id` and `mode` come from closed lists in the schema.
    public struct Client: Encodable, Sendable, Equatable {
        public var id: String
        public var displayName: String?
        /// Required by the schema.
        public var version: String
        public var platform: String
        public var deviceFamily: String?
        /// An IANA time zone, at most 64 characters.
        public var timeZone: String?
        public var mode: String

        public init(
            id: String,
            displayName: String? = nil,
            version: String,
            platform: String,
            deviceFamily: String? = nil,
            timeZone: String? = nil,
            mode: String
        ) {
            self.id = id
            self.displayName = displayName
            self.version = version
            self.platform = platform
            self.deviceFamily = deviceFamily
            self.timeZone = timeZone
            self.mode = mode
        }
    }

    /// The signed device proof.
    public struct Device: Encodable, Sendable, Equatable {
        public var id: String
        /// The raw public key as base64url without padding.
        public var publicKey: String
        /// The v3 payload's signature as base64url without padding.
        public var signature: String
        /// Unix milliseconds: the challenge's time.
        public var signedAt: Int64
        public var nonce: String

        public init(id: String, publicKey: String, signature: String, signedAt: Int64, nonce: String) {
            self.id = id
            self.publicKey = publicKey
            self.signature = signature
            self.signedAt = signedAt
            self.nonce = nonce
        }
    }

    /// The connect's credential: the shared gateway token in `token` while pairing, then the
    /// device token in `deviceToken`, where OpenClaw's gateway client sends a stored one.
    public struct Auth: Encodable, Sendable, Equatable {
        /// The shared gateway token. Sent only while pairing, and never stored.
        public var token: String?
        /// The device token from hello-ok, sent on every connect after pairing.
        public var deviceToken: String?

        public init(token: String? = nil, deviceToken: String? = nil) {
            self.token = token
            self.deviceToken = deviceToken
        }
    }

    public var minProtocol: Int
    public var maxProtocol: Int
    public var client: Client
    public var role: String?
    public var scopes: [String]?
    public var caps: [String]?
    public var device: Device?
    public var auth: Auth?

    public init(
        minProtocol: Int,
        maxProtocol: Int,
        client: Client,
        role: String? = nil,
        scopes: [String]? = nil,
        caps: [String]? = nil,
        device: Device? = nil,
        auth: Auth? = nil
    ) {
        self.minProtocol = minProtocol
        self.maxProtocol = maxProtocol
        self.client = client
        self.role = role
        self.scopes = scopes
        self.caps = caps
        self.device = device
        self.auth = auth
    }
}

/// The `connect` reply's payload when the gateway accepts the client.
public struct HelloOk: Decodable, Sendable, Equatable {
    public struct Server: Decodable, Sendable, Equatable {
        public let version: String
        public let connId: String
    }

    /// The session's grant. Store `deviceToken` (and `scopes`) when it is new.
    public struct Auth: Decodable, Sendable, Equatable {
        /// How this connection authenticated, such as `token` or `device-token`.
        public let method: String?
        /// Present when the gateway issues or rotates this device's token.
        public let deviceToken: String?
        public let role: String
        public let scopes: [String]
        public let issuedAtMs: Int64?
    }

    /// Limits for this connection.
    public struct Policy: Decodable, Sendable, Equatable {
        /// The largest frame the gateway accepts, in bytes.
        public let maxPayload: Int
        public let maxBufferedBytes: Int
        /// Expect a tick at least this often; nothing for twice as long means the link is dead.
        public let tickIntervalMs: Int
        public let attachments: AttachmentLimits?
    }

    /// Decoded-size ceilings for one chat attachment, in bytes.
    public struct AttachmentLimits: Decodable, Sendable, Equatable {
        public let maxBytes: Int
        public let maxImageBytes: Int
    }

    public let protocolVersion: Int
    public let server: Server
    public let auth: Auth
    public let policy: Policy

    private enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol"
        case server
        case auth
        case policy
    }
}

extension ConnectParams.Auth: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        "Auth(token: \(Self.redacted(token)), deviceToken: \(Self.redacted(deviceToken)))"
    }

    public var debugDescription: String {
        description
    }

    public var customMirror: Mirror {
        Mirror(
            self,
            children: ["token": Self.redacted(token), "deviceToken": Self.redacted(deviceToken)],
            displayStyle: .struct
        )
    }

    private static func redacted(_ value: String?) -> String {
        value == nil ? "nil" : "<redacted>"
    }
}

extension HelloOk.Auth: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        let token = deviceToken == nil ? "nil" : "<redacted>"
        return "Auth(method: \(method ?? "nil"), deviceToken: \(token), role: \(role), scopes: \(scopes))"
    }

    public var debugDescription: String {
        description
    }

    public var customMirror: Mirror {
        Mirror(
            self,
            children: [
                "method": method ?? "nil",
                "deviceToken": deviceToken == nil ? "nil" : "<redacted>",
                "role": role,
                "scopes": scopes,
                "issuedAtMs": issuedAtMs as Any
            ],
            displayStyle: .struct
        )
    }
}
