// OpenVision OC - ConnectFailureAction.swift
// What the app does when a connect fails, by the error's detail code (docs/fork/PLAN.md section 6;
// the reasons for each row are in docs/fork/DECISIONS.md). Starts from the reference clients'
// pause lists in OpenClaw 2026.11.3, packages/gateway-client/src/reconnect-policy.ts and
// OpenClawKit's GatewayErrors.swift (MIT; see THIRD_PARTY_NOTICES.md).

/// Why the app stopped connecting until you act.
public enum ConnectStopReason: String, Sendable, Equatable, CaseIterable {
    /// `AUTH_TOKEN_MISMATCH`: the shared gateway token you entered to pair is wrong.
    case gatewayTokenWrong
    /// `AUTH_TOKEN_MISSING`: the gateway wants its shared token, and the connect sent no token.
    case gatewayTokenMissing
    /// `PAIRING_REJECTED`: someone rejected this device on the gateway.
    case rejected
    /// `OPERATOR_ACCESS_DENIED`: the gateway's operator access policy doesn't admit this device.
    case accessDenied
    /// `AUTH_RATE_LIMITED`: too many failed attempts from this address.
    case rateLimited
    /// `PROTOCOL_MISMATCH` or `CLIENT_VERSION_MISMATCH`: this app and the gateway don't match.
    case updateApp
    /// The gateway wants something this app doesn't do: a password, a bootstrap token, an
    /// identity header or a verified user; the Control UI's checks; a device identity it didn't
    /// get; or a token it has no setting for.
    case unsupportedGatewayAuth

    /// A short sentence to show or speak.
    public var spokenMessage: String {
        switch self {
        case .gatewayTokenWrong:
            "That gateway token is wrong."
        case .gatewayTokenMissing:
            "The gateway wants its shared token."
        case .rejected:
            "This phone was rejected on the gateway."
        case .accessDenied:
            "The gateway's access policy refuses this phone."
        case .rateLimited:
            "Too many failed attempts. Wait a few minutes, then try again."
        case .updateApp:
            "The app and the gateway don't match. Update the app."
        case .unsupportedGatewayAuth:
            "The gateway wants a kind of sign-in this app doesn't have."
        }
    }
}

/// What to do after a failed connect.
public enum ConnectFailureAction: Sendable, Equatable {
    /// Reconnect with backoff. The server's `retryAfterMs` is the floor.
    case retry(retryAfterMs: Int?)
    /// Show the pending request so you can approve it. This doesn't reconnect by itself: the
    /// waiting screen decides when to try again (session 2.3).
    case waitForApproval(requestId: String?, gatewayAdvisesRetry: Bool)
    /// Drop the stored device token and keep the key, so the device id stays the same, then wait
    /// for you to start pairing again. Never retries by itself.
    case pairAgain
    /// Stop until you act.
    case stop(ConnectStopReason)

    private static let pairAgainCodes: Set<ConnectErrorCode> = [
        .authDeviceTokenMismatch,
        .authScopeMismatch,
        .pairingExpired
    ]

    private static let stopReasons: [ConnectErrorCode: ConnectStopReason] = [
        .authTokenMismatch: .gatewayTokenWrong,
        .authTokenMissing: .gatewayTokenMissing,
        .pairingRejected: .rejected,
        .operatorAccessDenied: .accessDenied,
        .authRateLimited: .rateLimited,
        .protocolMismatch: .updateApp,
        .clientVersionMismatch: .updateApp,
        .authTokenNotConfigured: .unsupportedGatewayAuth,
        .authPasswordMissing: .unsupportedGatewayAuth,
        .authPasswordMismatch: .unsupportedGatewayAuth,
        .authPasswordNotConfigured: .unsupportedGatewayAuth,
        .authBootstrapTokenInvalid: .unsupportedGatewayAuth,
        .authIdentityHeaderRequired: .unsupportedGatewayAuth,
        .authVerifiedUserRequired: .unsupportedGatewayAuth,
        .controlUiBuildMismatch: .unsupportedGatewayAuth,
        .controlUiOriginNotAllowed: .unsupportedGatewayAuth,
        .controlUiDeviceIdentityRequired: .unsupportedGatewayAuth,
        .deviceIdentityRequired: .unsupportedGatewayAuth
    ]

    /// The action for `error`, the reply to a failed connect.
    ///
    /// The shared gateway token travels in `auth.token` and the device token in
    /// `auth.deviceToken`, so the codes can't be confused: `AUTH_TOKEN_MISMATCH` and
    /// `AUTH_TOKEN_MISSING` are about the shared token, and a wrong device token gets
    /// `AUTH_DEVICE_TOKEN_MISMATCH`.
    public init(error: GatewayErrorShape) {
        guard let details = error.details, let code = details.code else {
            self = .retry(retryAfterMs: error.retryAfterMs)
            return
        }
        if code == .pairingRequired {
            let advisesRetry = details.recommendedNextStep == "wait_then_retry" || details.pauseReconnect == false
            self = .waitForApproval(requestId: details.requestId, gatewayAdvisesRetry: advisesRetry)
        } else if Self.pairAgainCodes.contains(code) {
            self = .pairAgain
        } else if let reason = Self.stopReasons[code] {
            self = .stop(reason)
        } else {
            self = .retry(retryAfterMs: error.retryAfterMs)
        }
    }

    /// True only for `retry`: every other action waits for you or for the waiting screen.
    public var retriesAutomatically: Bool {
        if case .retry = self { true } else { false }
    }

    /// True only for `pairAgain`.
    public var dropsDeviceToken: Bool {
        self == .pairAgain
    }
}
