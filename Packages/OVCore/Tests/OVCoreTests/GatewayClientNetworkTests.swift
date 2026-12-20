// OpenVision OC - GatewayClientNetworkTests.swift
// GatewayClient when the phone's network comes back (docs/fork/PLAN.md sections 6 and 12): a socket
// from before the outage is replaced at once, and the run in flight carries on.

import Foundation
@testable import OVCore
import Testing

@Suite(.timeLimit(.minutes(1)))
struct GatewayClientNetworkTests {
    private static let replaced = GatewaySocketClosed(code: 4000, reason: "network returned")

    @Test("A socket from before the outage closes 4000, the next opens at once, and the reply goes on")
    func replacesStaleSocket() async throws {
        let harness = try ClientHarness()
        let socket = try await harness.paired()
        socket.deliver(Frames.chat(seq: 1, runId: "test-run-1", state: "delta", deltaText: "Two", snapshot: "Two"))
        #expect(await harness.log.nextReply() == .text(runId: "test-run-1", fullText: "Two"))
        // The gateway's side is gone, but nothing told the phone.
        await harness.client.networkReturned()
        #expect(await socket.clientClosed() == Self.replaced)
        // No time passes on the clock: there's no backoff.
        let (next, historyId) = try await harness.connectHoldingHistory(1)
        next.deliver(Frames.history(id: historyId, inFlight: ("test-run-1", "Two meetings")))
        #expect(await harness.log.nextReply() == .text(runId: "test-run-1", fullText: "Two meetings"))
        next.deliver(Frames.chat(seq: 1, runId: "test-run-1", state: "final", snapshot: "Two meetings."))
        #expect(await harness.log.nextReply().withoutShape == .ended(
            runId: "test-run-1",
            outcome: .final,
            text: "Two meetings."
        ))
        #expect(harness.transport.openCount == 2)
    }

    @Test("A long reconnect delay is cut short")
    func cutsBackoffShort() async throws {
        let harness = try ClientHarness()
        let socket = try await harness.paired()
        socket.drop()
        _ = await harness.log.nextReconnectDelayMs()
        await harness.clock.sleepers(atLeast: 1)
        await harness.client.networkReturned()
        try await harness.connect(1)
        // The delay it replaced never opens a third socket.
        harness.clock.advance(by: .seconds(5))
        await Task.yield()
        #expect(harness.transport.openCount == 2)
    }

    @Test("Waiting for approval, it polls only while polling is on")
    func waitingForApproval() async throws {
        let harness = try ClientHarness()
        await harness.client.pair(gatewayToken: ClientHarness.gatewayToken)
        let (socket, connect) = try await harness.challenge(0)
        socket.deliver(Frames.connectError(id: connect.id, code: "PAIRING_REQUIRED", requestId: "test-request-1"))
        await harness.log.state(.waitingForApproval(requestId: "test-request-1", replaced: false))
        await harness.client.networkReturned()
        await harness.expectNoReconnect(sockets: 1)
        await harness.client.setApprovalPolling(true)
        await harness.client.networkReturned()
        _ = await harness.transport.socket(1)
        #expect(await harness.client.holdsGatewayToken)
    }

    @Test("A stopped client stays stopped")
    func stoppedStaysStopped() async throws {
        let harness = try ClientHarness(storedToken: ClientHarness.deviceToken)
        await harness.client.networkReturned()
        await harness.expectNoReconnect(sockets: 0)
        try await harness.client.start()
        try await harness.connect(0)
        await harness.client.stop()
        await harness.client.networkReturned()
        await harness.expectNoReconnect(sockets: 1)
    }
}
