// OpenVision OC - GatewayError.swift
// The gateway's error shape and the detail codes a failed connect carries. Codes and shapes
// follow OpenClaw 2026.11.3, packages/gateway-protocol/src/connect-error-details.ts and
// schema/frames.ts (MIT; see THIRD_PARTY_NOTICES.md).

import Foundation

/// An error in a `res` frame: `{code, message, details?, retryable?, retryAfterMs?}`.
public struct GatewayErrorShape: Error, Decodable, Sendable, Equatable {
    /// The top-level code, such as `NOT_PAIRED`, `INVALID_REQUEST` or `FORBIDDEN`.
    public let code: String
    public let message: String
    /// Structured details. A failed connect names its cause in `details.code`.
    public let details: GatewayErrorDetails?
    public let retryable: Bool?
    /// How long the server asks the client to wait, in milliseconds: a floor for backoff.
    public let retryAfterMs: Int?
}

/// The parts of `details` that decide what to do next. The schema leaves `details` open, so they
/// are read leniently: a missing field, or one of another type, reads as nil, and details that
/// aren't an object read as all nil.
public struct GatewayErrorDetails: Decodable, Sendable, Equatable {
    public let code: ConnectErrorCode?
    /// For `PAIRING_REQUIRED`: `not-paired`, `role-upgrade`, `scope-upgrade` or `metadata-upgrade`.
    public let reason: String?
    /// For `PAIRING_REQUIRED`: the pending request to approve.
    public let requestId: String?
    /// `retry_with_device_token`, `update_auth_configuration`, `update_auth_credentials`,
    /// `wait_then_retry` or `review_auth_configuration`.
    public let recommendedNextStep: String?
    /// For `PAIRING_REQUIRED`: false when the gateway wants the client to keep reconnecting.
    public let pauseReconnect: Bool?

    private enum CodingKeys: String, CodingKey {
        case code
        case reason
        case requestId
        case recommendedNextStep
        case pauseReconnect
    }

    public init(from decoder: any Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        code = Self.read(ConnectErrorCode.self, .code, in: container)
        reason = Self.read(String.self, .reason, in: container)
        requestId = Self.read(String.self, .requestId, in: container)
        recommendedNextStep = Self.read(String.self, .recommendedNextStep, in: container)
        pauseReconnect = Self.read(Bool.self, .pauseReconnect, in: container)
    }

    private static func read<Value: Decodable>(
        _ type: Value.Type,
        _ key: CodingKeys,
        in container: KeyedDecodingContainer<CodingKeys>?
    ) -> Value? {
        guard let container else { return nil }
        return try? container.decodeIfPresent(type, forKey: key)
    }
}

/// A failed connect's `details.code`. Open: a code missing from this list still decodes.
public struct ConnectErrorCode: RawRepresentable, Hashable, Sendable, Codable, ExpressibleByStringLiteral {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(stringLiteral value: String) {
        rawValue = value
    }

    public static let authRequired: Self = "AUTH_REQUIRED"
    public static let authUnauthorized: Self = "AUTH_UNAUTHORIZED"
    public static let authTokenMissing: Self = "AUTH_TOKEN_MISSING"
    public static let authTokenMismatch: Self = "AUTH_TOKEN_MISMATCH"
    public static let authTokenNotConfigured: Self = "AUTH_TOKEN_NOT_CONFIGURED"
    public static let authPasswordMissing: Self = "AUTH_PASSWORD_MISSING"
    public static let authPasswordMismatch: Self = "AUTH_PASSWORD_MISMATCH"
    public static let authPasswordNotConfigured: Self = "AUTH_PASSWORD_NOT_CONFIGURED"
    public static let authBootstrapTokenInvalid: Self = "AUTH_BOOTSTRAP_TOKEN_INVALID"
    public static let authDeviceTokenMismatch: Self = "AUTH_DEVICE_TOKEN_MISMATCH"
    public static let authScopeMismatch: Self = "AUTH_SCOPE_MISMATCH"
    public static let authRateLimited: Self = "AUTH_RATE_LIMITED"
    public static let authTailscaleIdentityMissing: Self = "AUTH_TAILSCALE_IDENTITY_MISSING"
    public static let authTailscaleProxyMissing: Self = "AUTH_TAILSCALE_PROXY_MISSING"
    public static let authTailscaleWhoisFailed: Self = "AUTH_TAILSCALE_WHOIS_FAILED"
    public static let authTailscaleIdentityMismatch: Self = "AUTH_TAILSCALE_IDENTITY_MISMATCH"
    public static let authIdentityHeaderRequired: Self = "AUTH_IDENTITY_HEADER_REQUIRED"
    public static let authVerifiedUserRequired: Self = "AUTH_VERIFIED_USER_REQUIRED"
    public static let authenticatedProfileUnavailable: Self = "AUTHENTICATED_PROFILE_UNAVAILABLE"
    public static let operatorAccessDenied: Self = "OPERATOR_ACCESS_DENIED"
    public static let controlUiBuildMismatch: Self = "CONTROL_UI_BUILD_MISMATCH"
    public static let controlUiOriginNotAllowed: Self = "CONTROL_UI_ORIGIN_NOT_ALLOWED"
    public static let protocolMismatch: Self = "PROTOCOL_MISMATCH"
    public static let controlUiDeviceIdentityRequired: Self = "CONTROL_UI_DEVICE_IDENTITY_REQUIRED"
    public static let deviceIdentityRequired: Self = "DEVICE_IDENTITY_REQUIRED"
    public static let deviceAuthInvalid: Self = "DEVICE_AUTH_INVALID"
    public static let deviceAuthDeviceIdMismatch: Self = "DEVICE_AUTH_DEVICE_ID_MISMATCH"
    public static let deviceAuthSignatureExpired: Self = "DEVICE_AUTH_SIGNATURE_EXPIRED"
    public static let deviceAuthNonceRequired: Self = "DEVICE_AUTH_NONCE_REQUIRED"
    public static let deviceAuthNonceMismatch: Self = "DEVICE_AUTH_NONCE_MISMATCH"
    public static let deviceAuthSignatureInvalid: Self = "DEVICE_AUTH_SIGNATURE_INVALID"
    public static let deviceAuthPublicKeyInvalid: Self = "DEVICE_AUTH_PUBLIC_KEY_INVALID"
    public static let pairingRequired: Self = "PAIRING_REQUIRED"
    public static let pairingRejected: Self = "PAIRING_REJECTED"
    public static let pairingExpired: Self = "PAIRING_EXPIRED"
    public static let clientVersionMismatch: Self = "CLIENT_VERSION_MISMATCH"
}
