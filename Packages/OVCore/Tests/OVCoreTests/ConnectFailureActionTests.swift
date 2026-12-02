// OpenVision OC - ConnectFailureActionTests.swift
// Error mapping (docs/fork/PLAN.md section 12): each gateway error code leads to retry, waiting
// for approval, pairing again or stopping; nothing but retry reconnects by itself, and only
// pairing again drops the device token.

import Foundation
import OVCore
import Testing

struct ConnectFailureActionTests {
    struct Row: Sendable, CustomTestStringConvertible {
        let code: String
        let sentToken: SentAuthToken
        let action: ConnectFailureAction

        var testDescription: String {
            "\(code) after sending the \(sentToken == .gatewayToken ? "gateway" : "device") token"
        }
    }

    static let rows: [Row] = [
        Row(code: "AUTH_TOKEN_MISMATCH", sentToken: .gatewayToken, action: .stop(.gatewayTokenWrong)),
        Row(code: "AUTH_TOKEN_MISMATCH", sentToken: .deviceToken, action: .pairAgain),
        Row(code: "AUTH_TOKEN_MISSING", sentToken: .gatewayToken, action: .stop(.gatewayTokenMissing)),
        Row(code: "AUTH_TOKEN_MISSING", sentToken: .deviceToken, action: .stop(.gatewayTokenMissing)),
        Row(code: "AUTH_DEVICE_TOKEN_MISMATCH", sentToken: .deviceToken, action: .pairAgain),
        Row(code: "AUTH_SCOPE_MISMATCH", sentToken: .deviceToken, action: .pairAgain),
        Row(code: "PAIRING_EXPIRED", sentToken: .gatewayToken, action: .pairAgain),
        Row(code: "PAIRING_REJECTED", sentToken: .gatewayToken, action: .stop(.rejected)),
        Row(code: "OPERATOR_ACCESS_DENIED", sentToken: .deviceToken, action: .stop(.accessDenied)),
        Row(code: "AUTH_RATE_LIMITED", sentToken: .deviceToken, action: .stop(.rateLimited)),
        Row(code: "PROTOCOL_MISMATCH", sentToken: .deviceToken, action: .stop(.updateApp)),
        Row(code: "CLIENT_VERSION_MISMATCH", sentToken: .deviceToken, action: .stop(.updateApp)),
        Row(code: "AUTH_TOKEN_NOT_CONFIGURED", sentToken: .gatewayToken, action: .stop(.unsupportedGatewayAuth)),
        Row(code: "AUTH_PASSWORD_MISSING", sentToken: .gatewayToken, action: .stop(.unsupportedGatewayAuth)),
        Row(code: "AUTH_PASSWORD_MISMATCH", sentToken: .gatewayToken, action: .stop(.unsupportedGatewayAuth)),
        Row(code: "AUTH_PASSWORD_NOT_CONFIGURED", sentToken: .gatewayToken, action: .stop(.unsupportedGatewayAuth)),
        Row(code: "AUTH_BOOTSTRAP_TOKEN_INVALID", sentToken: .gatewayToken, action: .stop(.unsupportedGatewayAuth)),
        Row(code: "AUTH_IDENTITY_HEADER_REQUIRED", sentToken: .deviceToken, action: .stop(.unsupportedGatewayAuth)),
        Row(code: "AUTH_VERIFIED_USER_REQUIRED", sentToken: .deviceToken, action: .stop(.unsupportedGatewayAuth)),
        Row(code: "CONTROL_UI_BUILD_MISMATCH", sentToken: .deviceToken, action: .stop(.unsupportedGatewayAuth)),
        Row(code: "CONTROL_UI_ORIGIN_NOT_ALLOWED", sentToken: .deviceToken, action: .stop(.unsupportedGatewayAuth)),
        Row(
            code: "CONTROL_UI_DEVICE_IDENTITY_REQUIRED",
            sentToken: .deviceToken,
            action: .stop(.unsupportedGatewayAuth)
        ),
        Row(code: "DEVICE_IDENTITY_REQUIRED", sentToken: .deviceToken, action: .stop(.unsupportedGatewayAuth)),
        Row(code: "DEVICE_AUTH_SIGNATURE_INVALID", sentToken: .deviceToken, action: .retry(retryAfterMs: nil)),
        Row(code: "DEVICE_AUTH_SIGNATURE_EXPIRED", sentToken: .deviceToken, action: .retry(retryAfterMs: nil)),
        Row(code: "AUTH_TAILSCALE_WHOIS_FAILED", sentToken: .deviceToken, action: .retry(retryAfterMs: nil)),
        Row(code: "AUTHENTICATED_PROFILE_UNAVAILABLE", sentToken: .deviceToken, action: .retry(retryAfterMs: nil)),
        Row(code: "AUTH_UNAUTHORIZED", sentToken: .deviceToken, action: .retry(retryAfterMs: nil)),
        Row(code: "SOMETHING_NEW", sentToken: .deviceToken, action: .retry(retryAfterMs: nil))
    ]

    /// An error as the gateway sends it, decoded from JSON.
    private static func error(
        code: String?,
        retryAfterMs: Int? = nil,
        detailFields: String = ""
    ) throws -> GatewayErrorShape {
        var fields = [#""code": "INVALID_REQUEST""#, #""message": "connect failed""#]
        if let retryAfterMs {
            fields.append(#""retryAfterMs": \#(retryAfterMs)"#)
        }
        if let code {
            fields.append(#""details": {"code": "\#(code)"\#(detailFields)}"#)
        }
        let json = "{" + fields.joined(separator: ", ") + "}"
        return try GatewayJSON.decoder().decode(GatewayErrorShape.self, from: Data(json.utf8))
    }

    @Test("Each detail code leads to its action", arguments: rows)
    func mapping(row: Row) throws {
        let error = try Self.error(code: row.code)
        #expect(ConnectFailureAction(error: error, sentToken: row.sentToken) == row.action)
    }

    @Test("Every stop reason is reachable")
    func everyStopReasonUsed() {
        let reasons = Set(Self.rows.compactMap { row -> ConnectStopReason? in
            if case let .stop(reason) = row.action { reason } else { nil }
        })
        #expect(reasons == Set(ConnectStopReason.allCases))
    }

    @Test("Only retry reconnects by itself, and only pairAgain drops the device token")
    func automaticRetriesAndTokenDrops() {
        let actions = Self.rows.map(\.action) + [
            .waitForApproval(requestId: "test-request-1", gatewayAdvisesRetry: false),
            .waitForApproval(requestId: nil, gatewayAdvisesRetry: true),
            .retry(retryAfterMs: 60_000)
        ]
        for action in actions {
            switch action {
            case .retry:
                #expect(action.retriesAutomatically)
                #expect(!action.dropsDeviceToken)
            case .pairAgain:
                #expect(!action.retriesAutomatically)
                #expect(action.dropsDeviceToken)
            case .waitForApproval, .stop:
                #expect(!action.retriesAutomatically)
                #expect(!action.dropsDeviceToken)
            }
        }
    }

    @Test("The frames' failures: approval, pair again, rate limit, access denied, and a plain retry")
    func framesFailures() throws {
        let frames = try Fixtures.decode([ResponseFrame<HelloOk>].self, from: "frames/connect-errors.json")
        let actions = frames.compactMap(\.error).map { ConnectFailureAction(error: $0, sentToken: .deviceToken) }
        #expect(actions == [
            .waitForApproval(requestId: "test-request-1", gatewayAdvisesRetry: false),
            .pairAgain,
            .stop(.rateLimited),
            .stop(.accessDenied),
            .retry(retryAfterMs: 2_000)
        ])
    }

    @Test("PAIRING_REQUIRED waits; the gateway advises retrying only with wait_then_retry or pauseReconnect false")
    func pairingRequired() throws {
        let plain = try Self.error(code: "PAIRING_REQUIRED", detailFields: #", "requestId": "test-request-1""#)
        #expect(ConnectFailureAction(error: plain, sentToken: .gatewayToken) == .waitForApproval(
            requestId: "test-request-1",
            gatewayAdvisesRetry: false
        ))
        let waitThenRetry = try Self.error(
            code: "PAIRING_REQUIRED",
            detailFields: #", "recommendedNextStep": "wait_then_retry""#
        )
        #expect(ConnectFailureAction(error: waitThenRetry, sentToken: .gatewayToken) == .waitForApproval(
            requestId: nil,
            gatewayAdvisesRetry: true
        ))
        let keepReconnecting = try Self.error(code: "PAIRING_REQUIRED", detailFields: #", "pauseReconnect": false"#)
        #expect(ConnectFailureAction(error: keepReconnecting, sentToken: .gatewayToken) == .waitForApproval(
            requestId: nil,
            gatewayAdvisesRetry: true
        ))
    }

    @Test("Without a detail code, retry, with the server's retryAfterMs as the floor")
    func noDetailCode() throws {
        let error = try Self.error(code: nil, retryAfterMs: 2_000)
        #expect(ConnectFailureAction(error: error, sentToken: .deviceToken) == .retry(retryAfterMs: 2_000))
        let unknown = try Self.error(code: "SOMETHING_NEW", retryAfterMs: 45_000)
        #expect(ConnectFailureAction(error: unknown, sentToken: .deviceToken) == .retry(retryAfterMs: 45_000))
    }
}
