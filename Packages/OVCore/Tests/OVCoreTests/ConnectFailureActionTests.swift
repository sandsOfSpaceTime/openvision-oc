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
        let action: ConnectFailureAction

        var testDescription: String {
            code
        }
    }

    static let rows: [Row] = [
        Row(code: "AUTH_TOKEN_MISMATCH", action: .stop(.gatewayTokenWrong)),
        Row(code: "AUTH_TOKEN_MISSING", action: .stop(.gatewayTokenMissing)),
        Row(code: "AUTH_DEVICE_TOKEN_MISMATCH", action: .pairAgain),
        Row(code: "AUTH_SCOPE_MISMATCH", action: .pairAgain),
        Row(code: "PAIRING_EXPIRED", action: .pairAgain),
        Row(code: "PAIRING_REJECTED", action: .stop(.rejected)),
        Row(code: "OPERATOR_ACCESS_DENIED", action: .stop(.accessDenied)),
        Row(code: "AUTH_RATE_LIMITED", action: .stop(.rateLimited)),
        Row(code: "PROTOCOL_MISMATCH", action: .stop(.updateApp)),
        Row(code: "CLIENT_VERSION_MISMATCH", action: .stop(.updateApp)),
        Row(code: "AUTH_TOKEN_NOT_CONFIGURED", action: .stop(.unsupportedGatewayAuth)),
        Row(code: "AUTH_PASSWORD_MISSING", action: .stop(.unsupportedGatewayAuth)),
        Row(code: "AUTH_PASSWORD_MISMATCH", action: .stop(.unsupportedGatewayAuth)),
        Row(code: "AUTH_PASSWORD_NOT_CONFIGURED", action: .stop(.unsupportedGatewayAuth)),
        Row(code: "AUTH_BOOTSTRAP_TOKEN_INVALID", action: .stop(.unsupportedGatewayAuth)),
        Row(code: "AUTH_IDENTITY_HEADER_REQUIRED", action: .stop(.unsupportedGatewayAuth)),
        Row(code: "AUTH_VERIFIED_USER_REQUIRED", action: .stop(.unsupportedGatewayAuth)),
        Row(code: "CONTROL_UI_BUILD_MISMATCH", action: .stop(.unsupportedGatewayAuth)),
        Row(code: "CONTROL_UI_ORIGIN_NOT_ALLOWED", action: .stop(.unsupportedGatewayAuth)),
        Row(code: "CONTROL_UI_DEVICE_IDENTITY_REQUIRED", action: .stop(.unsupportedGatewayAuth)),
        Row(code: "DEVICE_IDENTITY_REQUIRED", action: .stop(.unsupportedGatewayAuth)),
        Row(code: "DEVICE_AUTH_SIGNATURE_INVALID", action: .retry(retryAfterMs: nil)),
        Row(code: "DEVICE_AUTH_SIGNATURE_EXPIRED", action: .retry(retryAfterMs: nil)),
        Row(code: "AUTH_TAILSCALE_WHOIS_FAILED", action: .retry(retryAfterMs: nil)),
        Row(code: "AUTHENTICATED_PROFILE_UNAVAILABLE", action: .retry(retryAfterMs: nil)),
        Row(code: "AUTH_UNAUTHORIZED", action: .retry(retryAfterMs: nil)),
        Row(code: "SOMETHING_NEW", action: .retry(retryAfterMs: nil))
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
        #expect(ConnectFailureAction(error: error) == row.action)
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

    @Test("The recorded failures: approval, wrong gateway token, revoked device token")
    func framesFailures() throws {
        let frames = try Fixtures.decode([ResponseFrame<HelloOk>].self, from: "frames/connect-errors.json")
        let actions = frames.compactMap(\.error).map { ConnectFailureAction(error: $0) }
        #expect(actions == [
            .waitForApproval(requestId: "test-request-1", gatewayAdvisesRetry: false),
            .stop(.gatewayTokenWrong),
            .pairAgain
        ])
    }

    @Test("The hand-written failures: rate limit, access denied, retry")
    func unrecordedFailures() throws {
        let frames = try Fixtures.decode([ResponseFrame<HelloOk>].self, from: "frames/connect-errors-unrecorded.json")
        let actions = frames.compactMap(\.error).map { ConnectFailureAction(error: $0) }
        #expect(actions == [.stop(.rateLimited), .stop(.accessDenied), .retry(retryAfterMs: 2_000)])
    }

    @Test("PAIRING_REQUIRED waits; the gateway advises retrying only with wait_then_retry or pauseReconnect false")
    func pairingRequired() throws {
        let plain = try Self.error(code: "PAIRING_REQUIRED", detailFields: #", "requestId": "test-request-1""#)
        #expect(ConnectFailureAction(error: plain) == .waitForApproval(
            requestId: "test-request-1",
            gatewayAdvisesRetry: false
        ))
        let waitThenRetry = try Self.error(
            code: "PAIRING_REQUIRED",
            detailFields: #", "recommendedNextStep": "wait_then_retry""#
        )
        #expect(ConnectFailureAction(error: waitThenRetry) == .waitForApproval(
            requestId: nil,
            gatewayAdvisesRetry: true
        ))
        let keepReconnecting = try Self.error(code: "PAIRING_REQUIRED", detailFields: #", "pauseReconnect": false"#)
        #expect(ConnectFailureAction(error: keepReconnecting) == .waitForApproval(
            requestId: nil,
            gatewayAdvisesRetry: true
        ))
    }

    @Test("Without a detail code, retry, with the server's retryAfterMs as the floor")
    func noDetailCode() throws {
        let error = try Self.error(code: nil, retryAfterMs: 2_000)
        #expect(ConnectFailureAction(error: error) == .retry(retryAfterMs: 2_000))
        let unknown = try Self.error(code: "SOMETHING_NEW", retryAfterMs: 45_000)
        #expect(ConnectFailureAction(error: unknown) == .retry(retryAfterMs: 45_000))
    }

    @Test("Every stop reason has its own sentence")
    func stopReasonMessages() {
        let messages = ConnectStopReason.allCases.map(\.spokenMessage)
        #expect(Set(messages).count == messages.count)
        #expect(messages.allSatisfy { $0.hasSuffix(".") })
    }
}
