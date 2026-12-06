// OpenVision OC - GatewayClientTests.swift
// GatewayClient's connection rules (docs/fork/PLAN.md sections 6 and 12), on a scripted transport
// and a test clock: the challenge and hello-ok deadlines, which token each connect sends, ticks
// and backoff. Refusals are in GatewayClientRefusalTests.swift. Nothing sleeps: each test waits
// for what the client does, then moves the clock.

import Foundation
@testable import OVCore
import Testing

@Suite(.timeLimit(.minutes(1)))
struct GatewayClientTests {
    // MARK: Handshake

    @Test("No challenge in 30 s closes 1008 and reconnects")
    func challengeTimeout() async throws {
        let harness = try ClientHarness()
        await harness.client.pair(gatewayToken: ClientHarness.gatewayToken)
        let socket = await harness.transport.socket(0)
        await harness.clock.advance(by: .seconds(29), afterSleepers: 1)
        #expect(socket.clientClose == nil)
        harness.clock.advance(by: .seconds(1))
        #expect(await socket.clientClosed() == GatewaySocketClosed(code: 1008, reason: "connect challenge timeout"))
        let delayMs = await harness.waitOutReconnect()
        #expect((1_000...1_200).contains(delayMs))
        _ = await harness.transport.socket(1)
    }

    @Test("A challenge without a nonce closes 1008 and reconnects")
    func challengeWithoutNonce() async throws {
        let harness = try ClientHarness()
        await harness.client.pair(gatewayToken: ClientHarness.gatewayToken)
        let socket = await harness.transport.socket(0)
        let payload: [String: Any] = ["ts": 1_737_264_000_000]
        socket.deliver(Frames.json(["type": "event", "event": "connect.challenge", "payload": payload]))
        let closed = await socket.clientClosed()
        #expect(closed == GatewaySocketClosed(code: 1008, reason: "connect challenge missing nonce"))
        await harness.waitOutReconnect()
        _ = await harness.transport.socket(1)
    }

    @Test("No hello-ok in 30 s after connect closes 4000 and reconnects")
    func helloTimeout() async throws {
        let harness = try ClientHarness()
        await harness.client.pair(gatewayToken: ClientHarness.gatewayToken)
        let (socket, _) = try await harness.challenge(0)
        await harness.clock.advance(by: .seconds(30), afterSleepers: 1)
        #expect(await socket.clientClosed() == GatewaySocketClosed(code: 4000, reason: "connect timeout"))
        await harness.waitOutReconnect()
        _ = await harness.transport.socket(1)
    }

    @Test("Pairing sends only the shared token; hello-ok saves the device token and wipes the shared one")
    func pairingSavesDeviceToken() async throws {
        let harness = try ClientHarness()
        await harness.client.pair(gatewayToken: ClientHarness.gatewayToken)
        let (socket, connect) = try await harness.challenge(0)
        #expect(connect.params["auth"] == .object(["token": .string(ClientHarness.gatewayToken)]))
        #expect(connect.params["client"]?["id"]?.string == "cli")
        #expect(connect.params["role"]?.string == "operator")
        socket.deliver(try Frames.helloOk(id: connect.id))
        let connected = await harness.log.next { event in
            if case .state(.connected) = event { true } else { false }
        }
        guard case let .state(.connected(connection)) = connected else {
            Issue.record("not connected")
            return
        }
        #expect(connection.authMethod == "token")
        #expect(connection.scopes == ["operator.read", "operator.write"])
        #expect(connection.policy.tickIntervalMs == 30_000)
        await harness.client.storeWritesFinished()
        #expect(harness.store.token == ClientHarness.deviceToken)
        #expect(await !harness.client.holdsGatewayToken)
    }

    @Test("After pairing, a connect sends only the device token, signed over it")
    func reconnectUsesDeviceToken() async throws {
        let harness = try ClientHarness()
        let socket = try await harness.paired()
        socket.drop()
        await harness.waitOutReconnect()
        let (_, connect) = try await harness.challenge(1)
        #expect(connect.params["auth"] == .object(["deviceToken": .string(ClientHarness.deviceToken.token)]))
        let device = try #require(connect.params["device"])
        let challenge = try Fixtures.decode(EventFrame<ConnectChallenge>.self, from: "frames/connect-challenge.json")
        let fields = DeviceAuthFields(
            deviceId: harness.identity.deviceId,
            client: .init(id: "cli", mode: "cli", platform: "ios", deviceFamily: "iPhone"),
            role: "operator",
            scopes: ["operator.read", "operator.write"],
            signedAtMs: try #require(challenge.payload?.issuedAtMs),
            token: ClientHarness.deviceToken.token,
            nonce: try #require(challenge.payload?.nonce)
        )
        #expect(DeviceIdentity.isValidSignature(
            try #require(device["signature"]?.string),
            of: DeviceAuthPayload.v3(fields),
            publicKey: harness.identity.publicKeyBase64URL
        ))
    }

    @Test("start() connects with the stored device token")
    func startWithStoredToken() async throws {
        let harness = try ClientHarness(storedToken: ClientHarness.deviceToken)
        try await harness.client.start()
        let (_, connect) = try await harness.challenge(0)
        #expect(connect.params["auth"] == .object(["deviceToken": .string(ClientHarness.deviceToken.token)]))
    }

    @Test("start() without a stored device token asks to pair and opens nothing")
    func startWithoutToken() async throws {
        let harness = try ClientHarness()
        try await harness.client.start()
        await harness.log.state(.pairAgain)
        await harness.expectNoReconnect(sockets: 0)
    }

    // MARK: Staying connected

    @Test("Twice the tick interval without a frame closes 4000 and reconnects")
    func tickTimeout() async throws {
        let harness = try ClientHarness()
        // chat.history stays pending, so its timeout and the watchdog make two sleepers.
        let socket = try await harness.paired(history: nil)
        await harness.clock.advance(by: .seconds(30), afterSleepers: 2)
        await harness.clock.advance(by: .seconds(30), afterSleepers: 1)
        #expect(await socket.clientClosed() == GatewaySocketClosed(code: 4000, reason: "tick timeout"))
        await harness.waitOutReconnect()
        _ = await harness.transport.socket(1)
    }

    @Test("Any frame inside the window keeps the socket open")
    func tickKeepsAlive() async throws {
        let harness = try ClientHarness()
        let socket = try await harness.paired(history: nil)
        await harness.clock.advance(by: .seconds(30), afterSleepers: 2)
        // A tick at 45 s. The answered request after it proves the client read the tick.
        harness.clock.advance(by: .seconds(15))
        let client = harness.client
        let pending = Task { try await client.history(limit: 1) }
        let request = try await socket.nextRequest()
        socket.deliver(Frames.tick(seq: 1))
        socket.deliver(Frames.history(id: request.id))
        _ = try await pending.value
        // The checks at 60 s and 90 s see 15 s and 45 s of silence, and the watchdog sleeps again.
        await harness.clock.advance(by: .seconds(15), afterSleepers: 1)
        await harness.clock.advance(by: .seconds(30), afterSleepers: 1)
        await harness.clock.sleepers(atLeast: 1)
        #expect(socket.clientClose == nil)
        // At 120 s it's been 75 s.
        harness.clock.advance(by: .seconds(30))
        #expect(await socket.clientClosed() == GatewaySocketClosed(code: 4000, reason: "tick timeout"))
    }

    @Test("Reconnect delays start at 1-1.2 s and double; hello-ok resets them")
    func backoffDoublesAndResets() async throws {
        let harness = try ClientHarness()
        await harness.client.pair(gatewayToken: ClientHarness.gatewayToken)
        var delays: [Int] = []
        for index in 0..<3 {
            await harness.transport.socket(index).drop()
            delays.append(await harness.waitOutReconnect())
        }
        #expect((1_000...1_200).contains(delays[0]))
        #expect((2_000...2_400).contains(delays[1]))
        #expect((4_000...4_800).contains(delays[2]))
        let socket = try await harness.connect(3)
        socket.drop()
        #expect((1_000...1_200).contains(await harness.log.nextReconnectDelayMs()))
    }

    @Test("A refusal's retryAfterMs is the floor for the next delay")
    func retryAfterIsTheFloor() async throws {
        let harness = try ClientHarness()
        await harness.client.pair(gatewayToken: ClientHarness.gatewayToken)
        let (socket, connect) = try await harness.challenge(0)
        let error: [String: Any] = [
            "code": "UNAVAILABLE",
            "message": "starting",
            "retryable": true,
            "retryAfterMs": 5_000
        ]
        socket.deliver(Frames.json(["type": "res", "id": connect.id, "ok": false, "error": error]))
        #expect((5_000...6_000).contains(await harness.log.nextReconnectDelayMs()))
    }

    @Test("A socket that can't open reconnects with backoff")
    func openFailureRetries() async throws {
        let harness = try ClientHarness()
        harness.transport.failOpens(1)
        await harness.client.pair(gatewayToken: ClientHarness.gatewayToken)
        #expect(await harness.log.nextClose().code == 1006)
        await harness.waitOutReconnect()
        _ = await harness.transport.socket(0)
    }
}
