// OpenVision OC - GatewayClientRefusalTests.swift
// GatewayClient's refusals (docs/fork/PLAN.md sections 6 and 12), on a scripted transport and a
// test clock: the connect-error table, approval polling, 4001, stop() and redaction. Nothing
// sleeps.

import Foundation
@testable import OVCore
import Testing

@Suite(.timeLimit(.minutes(1)))
struct GatewayClientRefusalTests {
    // MARK: Connect errors

    struct Refusal: Sendable, CustomTestStringConvertible {
        let code: String
        /// nil when the client reconnects by itself.
        let state: GatewayClient.State?
        let deletesToken: Bool

        var testDescription: String {
            code
        }
    }

    static let refusals: [Refusal] = [
        Refusal(
            code: "PAIRING_REQUIRED",
            state: .waitingForApproval(requestId: "test-request-1", replaced: false),
            deletesToken: false
        ),
        Refusal(code: "AUTH_DEVICE_TOKEN_MISMATCH", state: .pairAgain, deletesToken: true),
        Refusal(code: "AUTH_SCOPE_MISMATCH", state: .pairAgain, deletesToken: true),
        Refusal(code: "PAIRING_EXPIRED", state: .pairAgain, deletesToken: true),
        Refusal(code: "AUTH_TOKEN_MISMATCH", state: .stopped(.gatewayTokenWrong), deletesToken: false),
        Refusal(code: "AUTH_TOKEN_MISSING", state: .stopped(.gatewayTokenMissing), deletesToken: false),
        Refusal(code: "PAIRING_REJECTED", state: .stopped(.rejected), deletesToken: false),
        Refusal(code: "OPERATOR_ACCESS_DENIED", state: .stopped(.accessDenied), deletesToken: false),
        Refusal(code: "AUTH_RATE_LIMITED", state: .stopped(.rateLimited), deletesToken: false),
        Refusal(code: "PROTOCOL_MISMATCH", state: .stopped(.updateApp), deletesToken: false),
        Refusal(code: "CLIENT_VERSION_MISMATCH", state: .stopped(.updateApp), deletesToken: false),
        Refusal(code: "AUTH_PASSWORD_MISSING", state: .stopped(.unsupportedGatewayAuth), deletesToken: false),
        Refusal(code: "SOMETHING_NEW", state: nil, deletesToken: false)
    ]

    @Test(
        "Each connect error gives its state, keeps or deletes the token, and only retry reconnects",
        arguments: refusals
    )
    func connectErrorTable(_ refusal: Refusal) async throws {
        let harness = try ClientHarness(storedToken: ClientHarness.deviceToken)
        try await harness.client.start()
        let (socket, connect) = try await harness.challenge(0)
        socket.deliver(Frames.connectError(id: connect.id, code: refusal.code, requestId: "test-request-1"))
        #expect(await socket.clientClosed().code == 1000)
        if let state = refusal.state {
            await harness.log.state(state)
            await harness.expectNoReconnect(sockets: 1)
        } else {
            await harness.waitOutReconnect()
            _ = await harness.transport.socket(1)
        }
        await harness.client.storeWritesFinished()
        #expect(harness.store.token == (refusal.deletesToken ? nil : ClientHarness.deviceToken))
    }

    @Test("A stop wipes the shared token")
    func stopWipesSharedToken() async throws {
        let harness = try ClientHarness()
        await harness.client.pair(gatewayToken: ClientHarness.gatewayToken)
        let (socket, connect) = try await harness.challenge(0)
        socket.deliver(Frames.connectError(id: connect.id, code: "AUTH_TOKEN_MISMATCH"))
        await harness.log.state(.stopped(.gatewayTokenWrong))
        #expect(await !harness.client.holdsGatewayToken)
    }

    // MARK: Approval

    /// Delivers a pairing refusal to socket `index` and waits until the client has closed it.
    private func refusePairing(_ harness: ClientHarness, socket index: Int, requestId: String) async throws {
        let (socket, connect) = try await harness.challenge(index)
        #expect(connect.params["auth"] == .object(["token": .string(ClientHarness.gatewayToken)]))
        socket.deliver(Frames.connectError(id: connect.id, code: "PAIRING_REQUIRED", requestId: requestId))
        _ = await socket.clientClosed()
    }

    @Test("Approval polling connects every 3 s while on, keeps the request, and hello-ok ends it")
    func approvalPolling() async throws {
        let harness = try ClientHarness()
        await harness.client.pair(gatewayToken: ClientHarness.gatewayToken)
        try await refusePairing(harness, socket: 0, requestId: "test-request-1")
        let waiting = GatewayClient.State.waitingForApproval(requestId: "test-request-1", replaced: false)
        await harness.log.state(waiting)
        await harness.expectNoReconnect(sockets: 1)

        await harness.client.setApprovalPolling(true)
        await harness.clock.advance(by: .seconds(3), afterSleepers: 1)
        try await refusePairing(harness, socket: 1, requestId: "test-request-1")
        await harness.clock.advance(by: .seconds(3), afterSleepers: 1)
        try await harness.connect(2)
        _ = await harness.log.next { event in
            if case .state(.connected) = event { true } else { false }
        }
        await harness.client.storeWritesFinished()
        #expect(harness.store.token == ClientHarness.deviceToken)
        // The polls kept the waiting state: one `connecting`, one waiting, then connected.
        #expect(harness.log.states.filter { $0 == .connecting }.count == 1)
        #expect(harness.log.states.filter { $0 == waiting }.count == 1)
    }

    @Test("A changed request id stops polling and reports the new request")
    func approvalRequestReplaced() async throws {
        let harness = try ClientHarness()
        await harness.client.setApprovalPolling(true)
        await harness.client.pair(gatewayToken: ClientHarness.gatewayToken)
        try await refusePairing(harness, socket: 0, requestId: "test-request-1")
        await harness.clock.advance(by: .seconds(3), afterSleepers: 1)
        try await refusePairing(harness, socket: 1, requestId: "test-request-2")
        await harness.log.state(.waitingForApproval(requestId: "test-request-2", replaced: true))
        await harness.expectNoReconnect(sockets: 2)

        // Polling on again acknowledges the new request and polls for it.
        await harness.client.setApprovalPolling(true)
        await harness.log.state(.waitingForApproval(requestId: "test-request-2", replaced: false))
        await harness.clock.advance(by: .seconds(3), afterSleepers: 1)
        _ = await harness.transport.socket(2)
    }

    @Test("Turning approval polling off cancels the next poll")
    func approvalPollingOff() async throws {
        let harness = try ClientHarness()
        await harness.client.setApprovalPolling(true)
        await harness.client.pair(gatewayToken: ClientHarness.gatewayToken)
        try await refusePairing(harness, socket: 0, requestId: "test-request-1")
        await harness.clock.sleepers(atLeast: 1)
        await harness.client.setApprovalPolling(false)
        await harness.expectNoReconnect(sockets: 1)
        // reconnectNow() still polls once by hand.
        await harness.client.reconnectNow()
        _ = await harness.transport.socket(1)
    }

    // MARK: Revoke and stop

    @Test("4001 device removed reconnects once; AUTH_DEVICE_TOKEN_MISMATCH deletes the token and stops")
    func deviceRemoved() async throws {
        let harness = try ClientHarness(storedToken: ClientHarness.deviceToken)
        try await harness.client.start()
        let socket = try await harness.connect(0, hello: { id in
            Frames.helloOk(id: id, method: "device-token", deviceToken: nil)
        })
        socket.serverClose(code: 4001, reason: "device removed")
        #expect(await harness.log.nextClose() == GatewaySocketClosed(code: 4001, reason: "device removed"))
        await harness.waitOutReconnect()
        let (next, connect) = try await harness.challenge(1)
        next.deliver(Frames.connectError(id: connect.id, code: "AUTH_DEVICE_TOKEN_MISMATCH"))
        await harness.log.state(.pairAgain)
        await harness.client.storeWritesFinished()
        #expect(harness.store.token == nil)
        #expect(harness.store.operations.last == .delete)
        await harness.expectNoReconnect(sockets: 2)
    }

    @Test("stop() closes 1000, fails pending requests and never reconnects")
    func stopCloses() async throws {
        let harness = try ClientHarness()
        let socket = try await harness.paired()
        let client = harness.client
        let pending = Task {
            try await client.send(ChatTurn(sessionKey: ClientHarness.session, message: "Hello"))
        }
        #expect(try await socket.nextRequest().method == GatewayMethod.chatSend)
        await client.stop()
        #expect(await socket.clientClosed() == GatewaySocketClosed(code: 1000, reason: "client stop"))
        let result = await pending.result
        #expect(throws: GatewayClientError.connectionLost) { try result.get() }
        await harness.log.state(.idle)
        await harness.expectNoReconnect(sockets: 1)
        await #expect(throws: GatewayClientError.notConnected) {
            try await client.history()
        }
    }

    // MARK: Redaction

    @Test("Nothing the client reports or throws prints a token")
    func redaction() async throws {
        let harness = try ClientHarness()
        let gatewaySecret = "test-gateway-token-SECRET"
        let deviceSecret = "test-device-token-SECRET"
        await harness.client.pair(gatewayToken: gatewaySecret)
        let (socket, connect) = try await harness.challenge(0)
        socket.deliver(Frames.helloOk(id: connect.id, method: "token", deviceToken: deviceSecret))
        _ = await harness.log.next { event in
            if case .state(.connected) = event { true } else { false }
        }
        socket.drop()
        await harness.waitOutReconnect()
        let (next, reconnect) = try await harness.challenge(1)
        #expect(reconnect.params["auth"]?["deviceToken"]?.string == deviceSecret)
        next.deliver(Frames.connectError(id: reconnect.id, code: "AUTH_DEVICE_TOKEN_MISMATCH"))
        await harness.log.state(.pairAgain)
        await harness.client.storeWritesFinished()

        var printed = harness.log.all.flatMap { [String(describing: $0), String(reflecting: $0)] }
        printed.append(String(describing: await harness.client.state))
        printed.append(String(describing: harness.store.operations))
        printed.append(String(reflecting: harness.store.operations))
        printed.append(String(describing: harness.client))
        let errors: [GatewayClientError] = [
            .notConnected,
            .connectionLost,
            .timedOut,
            .requestFailed(code: "X", message: "y")
        ]
        for error in errors {
            printed.append(String(describing: error) + error.spokenMessage)
        }
        for text in printed {
            #expect(!text.contains("SECRET"), "printed a token: \(text.prefix(80))")
        }
        let saved = DeviceToken(token: deviceSecret, role: "operator", scopes: ["operator.read", "operator.write"])
        #expect(harness.store.operations.contains(.save(saved)))
    }
}
