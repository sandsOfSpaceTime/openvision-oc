// OpenVision OC - GatewayServiceTests.swift
// The app's connection against a scripted gateway (docs/fork/PLAN.md sections 7 and 12): the
// background and the voice flag, the network, a revoked device, resends, and what Diagnostics keeps.

import OVCore
import UIKit
import XCTest
@testable import OpenVision

@MainActor
final class GatewayServiceTests: XCTestCase {
    private var rig: GatewayRig!

    override func setUp() async throws {
        rig = GatewayRig()
    }

    override func tearDown() async throws {
        rig.tearDown()
    }

    private func turn(_ message: String = "What's on today?") -> ChatTurn {
        ChatTurn(sessionKey: rig.service.sessionKey, message: message)
    }

    // MARK: - Connecting

    func testNothingHappensBeforePairing() async {
        rig.settings.gatewayAddress = GatewayRig.address
        rig.service.start()
        await rig.service.settled()
        XCTAssertEqual(rig.transport.openCount, 0)
        XCTAssertEqual(rig.service.connectionState, .disconnected)
        XCTAssertEqual(rig.settings.cleanups, 1, "upstream's saved token is removed at launch")
        XCTAssertNil(rig.keys.deviceId, "no key until you pair")
    }

    func testAPairedAppConnectsWithItsDeviceToken() async throws {
        try await rig.savePairing()
        rig.service.start()
        let (socket, connect) = try await rig.challenge(0)
        XCTAssertEqual(connect.params["auth"]?["deviceToken"]?.string, GatewayRig.deviceToken)
        XCTAssertNil(connect.params["auth"]?["token"])
        socket.deliver(Frames.helloOk(id: connect.id, method: "device-token", deviceToken: nil))
        await rig.eventuallyConnected()
        XCTAssertTrue(rig.service.isPaired)
    }

    func testAnotherAddressNeedsItsOwnPairing() async throws {
        let socket = try await rig.connected()
        rig.settings.gatewayAddress = "wss://other.example"
        rig.service.settingsChanged()
        let closed = await socket.clientClosed()
        XCTAssertEqual(closed.code, GatewayCloseCode.normal)
        await rig.service.settled()
        XCTAssertEqual(rig.transport.openCount, 1, "the token isn't sent to another host")
        XCTAssertFalse(rig.service.isPaired)
        XCTAssertEqual(rig.service.connectionState, .disconnected)
    }

    func testARevokedDevicePairsAgainAndNeverRetries() async throws {
        let socket = try await rig.connected()
        socket.serverClose(code: 4001, reason: "device token revoked")
        await rig.eventually("reconnecting") { rig.service.connectionState.isAttempting }
        rig.clock.advance(by: .seconds(60))
        try await rig.refuse(1, code: "AUTH_DEVICE_TOKEN_MISMATCH")
        await rig.eventually("pair again") { rig.service.state == .pairAgain }
        await rig.eventually("the token is deleted") { !rig.service.isPaired }
        guard case .failed = rig.service.connectionState else {
            return XCTFail("\(rig.service.connectionState)")
        }
        // Not by itself, and not after a trip to the background either.
        rig.clock.advance(by: .seconds(3_600))
        rig.enterBackground()
        rig.enterForeground()
        await rig.service.settled()
        XCTAssertEqual(rig.transport.openCount, 2)
    }

    func testALaunchBeforeTheFirstUnlockConnectsOnceUnlocked() async throws {
        try await rig.savePairing()
        rig.isLocked = true
        rig.service.start()
        await rig.service.settled()
        XCTAssertEqual(rig.transport.openCount, 0)
        XCTAssertTrue(rig.service.isPaired, "locked isn't unpaired")
        XCTAssertEqual(rig.service.connectionState, .failed("Unlock the phone once, then try again."))

        rig.isLocked = false
        rig.notifications.post(name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
        try await rig.connect(0)
        await rig.eventuallyConnected()
    }

    // MARK: - Background

    func testTheBackgroundClosesAndTheForegroundConnects() async throws {
        let socket = try await rig.connected()
        rig.enterBackground()
        let closed = await socket.clientClosed()
        XCTAssertEqual(closed.code, GatewayCloseCode.normal)
        await rig.eventually("suspended") { rig.service.connectionState == .suspended }
        rig.clock.advance(by: .seconds(600))
        XCTAssertEqual(rig.transport.openCount, 1)

        rig.enterForeground()
        try await rig.connect(1)
        await rig.eventuallyConnected()
    }

    func testAVoiceSessionKeepsTheConnectionInTheBackground() async throws {
        let socket = try await rig.connected()
        XCTAssertFalse(rig.service.isVoiceSessionActive, "off until phase 3")
        rig.service.isVoiceSessionActive = true
        rig.enterBackground()
        await rig.service.settled()
        XCTAssertNil(socket.clientClose)
        XCTAssertEqual(rig.service.connectionState, .connected)

        // The session ends while the phone is still in a pocket.
        rig.service.isVoiceSessionActive = false
        let closed = await socket.clientClosed()
        XCTAssertEqual(closed.code, GatewayCloseCode.normal)
        await rig.eventually("suspended") { rig.service.connectionState == .suspended }
    }

    func testAReplyThatStartedBeforeTheBackgroundIsFoundAgain() async throws {
        let socket = try await rig.connected()
        let question = turn()
        let sending = Task { try await rig.service.send(question, from: .chat) }
        rig.accept(try await socket.nextRequest(), on: socket)
        _ = try await sending.value
        let runId = question.params.idempotencyKey

        rig.enterBackground()
        _ = await socket.clientClosed()
        rig.enterForeground()
        let next = try await rig.connect(1, inFlight: (runId, "You have"))
        next.deliver(Frames.chat(seq: 1, runId: runId, state: "final", snapshot: "You have two meetings."))
        let expected = GatewayReply(
            origin: .chat, reply: .ended(runId: runId, outcome: .final, text: "You have two meetings.")
        )
        await rig.eventually("the reply") {
            rig.replies.last.map { GatewayReply(origin: $0.origin, reply: $0.reply.withoutShape) } == expected
        }
    }

    // MARK: - Network

    func testTheNetworkComingBackReplacesTheSocketAtOnce() async throws {
        let socket = try await rig.connected()
        rig.network.set(false)
        XCTAssertEqual(rig.service.connectionState, .suspended)
        XCTAssertNil(socket.clientClose, "Tailscale may keep the socket alive")

        rig.network.set(true)
        let closed = await socket.clientClosed()
        XCTAssertEqual(closed.code, GatewayCloseCode.reconnect)
        try await rig.connect(1)
        await rig.eventuallyConnected()
    }

    func testTheSameNetworkStateTwiceDoesNothing() async throws {
        let socket = try await rig.connected()
        rig.network.set(true)
        await rig.service.settled()
        XCTAssertNil(socket.clientClose)
    }

    // MARK: - Turns

    func testALostConnectionSendsTheSameTurnOnceMore() async throws {
        let socket = try await rig.connected()
        let question = turn()
        let sending = Task { try await rig.service.send(question, from: .chat) }
        let first = try await socket.nextRequest()
        XCTAssertEqual(first.method, "chat.send")
        socket.drop()

        await rig.eventually("reconnecting") { rig.service.connectionState.isAttempting }
        rig.clock.advance(by: .seconds(30))
        // The turn may go again before or after the history request.
        let (next, others) = try await rig.connectCollecting(1)
        XCTAssertLessThanOrEqual(others.count, 1)
        let second: SentRequest
        if let resent = others.first {
            second = resent
        } else {
            second = try await next.nextRequest()
        }
        XCTAssertEqual(second.params["idempotencyKey"], first.params["idempotencyKey"])
        XCTAssertEqual(second.params["message"], first.params["message"])
        rig.accept(second, on: next)
        let reply = try await sending.value
        XCTAssertEqual(reply.ack?.runId, question.params.idempotencyKey)
    }

    func testATurnFailsWhenNoConnectionComes() async throws {
        let socket = try await rig.connected()
        rig.transport.failOpens(1_000)
        let question = turn()
        let sending = Task { try await rig.service.send(question, from: .chat) }
        _ = try await socket.nextRequest()
        socket.drop()
        await rig.clock.sleeper(lasting: GatewayService.connectionWait)
        rig.clock.advance(by: GatewayService.connectionWait)
        do {
            _ = try await sending.value
            XCTFail("sent without a connection")
        } catch {
            XCTAssertEqual(error as? GatewayClientError, .connectionLost)
            XCTAssertEqual(error.localizedDescription, GatewayClientError.connectionLost.spokenMessage)
        }
    }

    func testEachReplyNamesWhoAsked() async throws {
        let socket = try await rig.connected()
        let question = turn()
        let sending = Task { try await rig.service.send(question, from: .voice) }
        rig.accept(try await socket.nextRequest(), on: socket)
        _ = try await sending.value
        let runId = question.params.idempotencyKey
        socket.deliver(Frames.chat(seq: 1, runId: runId, state: "delta", deltaText: "Two", snapshot: "Two"))
        socket.deliver(Frames.chat(seq: 2, runId: runId, state: "final", snapshot: "Two meetings."))
        socket.deliver(Frames.chat(seq: 3, runId: "someone-else", state: "final", snapshot: "Hello."))
        await rig.eventually("both runs end") { rig.replies.last?.runId == "someone-else" }
        XCTAssertEqual(rig.replies.filter { $0.runId == runId }.map(\.origin), [.voice, .voice])
        XCTAssertEqual(rig.replies.first?.reply, .text(runId: runId, fullText: "Two"))
        XCTAssertEqual(rig.replies.last?.origin, .none)
    }

    // MARK: - Forget everything

    func testForgettingClosesAndDeletesTheIdentity() async throws {
        let socket = try await rig.connected()
        await rig.service.forget()
        let closed = await socket.clientClosed()
        XCTAssertEqual(closed.code, GatewayCloseCode.normal)
        XCTAssertFalse(rig.service.isPaired)
        XCTAssertEqual(rig.secrets.accessibilityByAccount(), [:])
        XCTAssertEqual(rig.service.connectionState, .disconnected)
    }

    // MARK: - What the rest of the app sees

    func testTheStateTheAppSees() {
        func map(
            _ state: GatewayClient.State, paused: Bool = false, problem: String? = nil, paired: Bool = true
        ) -> AIConnectionState {
            AIConnectionState(state, isPaused: paused, attempt: 2, startProblem: problem, isPaired: paired)
        }
        XCTAssertEqual(map(.idle), .disconnected)
        XCTAssertEqual(map(.idle, paused: true), .suspended)
        XCTAssertEqual(map(.idle, paused: true, paired: false), .disconnected)
        XCTAssertEqual(map(.idle, problem: "Unlock the phone"), .failed("Unlock the phone"))
        XCTAssertEqual(map(.connecting), .connecting)
        XCTAssertEqual(map(.reconnecting(delayMs: 500)), .reconnecting(attempt: 2))
        XCTAssertEqual(map(.reconnecting(delayMs: 500), paused: true), .suspended)
        XCTAssertEqual(map(.waitingForApproval(requestId: nil, replaced: false)), .connecting)
        XCTAssertEqual(map(.stopped(.accessDenied)), .failed(ConnectStopReason.accessDenied.spokenMessage))
        guard case .failed = map(.pairAgain) else { return XCTFail("pairAgain needs you") }
    }

    // MARK: - Diagnostics (D26)

    func testTheLogKeepsEachReplysShapeNotItsText() async throws {
        let socket = try await rig.connected()
        let question = turn()
        let sending = Task { try await rig.service.send(question, from: .chat) }
        rig.accept(try await socket.nextRequest(), on: socket)
        _ = try await sending.value
        let runId = question.params.idempotencyKey
        let reply = "Marigolds at noon."
        let message = "Monsoon on the tin roof."
        rig.deliverMessage(message, runId: runId, id: "m-1", seq: 1, messageSeq: 5, on: socket)
        socket.deliver(Frames.chat(seq: 2, runId: runId, state: "final", snapshot: reply))
        await rig.eventually("the reply") { rig.replies.contains { $0.reply.withoutShape == .ended(
            runId: runId, outcome: .final, text: reply
        ) } }
        OCLog.store.flush()
        let log = OCLog.store.logText()
        XCTAssertTrue(log.contains("Reply ended: final, \(reply.count) characters, message role assistant"), log)
        XCTAssertTrue(log.contains("Session message: \(message.count) characters, as sent, role assistant"), log)
        XCTAssertFalse(log.contains(reply))
        XCTAssertFalse(log.contains(message))
    }

    func testTheLogNamesNoAddressIdOrToken() async throws {
        let flow = PairingFlow(gateway: rig.service)
        flow.begin(address: GatewayRig.address, gatewayToken: GatewayRig.sharedToken)
        try await rig.refuse(0, code: "PAIRING_REQUIRED", requestId: GatewayRig.requestId)
        await rig.clock.sleeper(lasting: .seconds(3))
        rig.clock.advance(by: .seconds(3))
        let socket = try await rig.connect(1)
        await rig.eventually("paired") { rig.service.isPaired && flow.step == .paired }
        let deviceId = try XCTUnwrap(rig.keys.deviceId)
        socket.serverClose(code: 1012, reason: "restarting gateway.example")
        await rig.eventually("reconnecting") { rig.service.connectionState.isAttempting }
        rig.clock.advance(by: .seconds(60))
        try await rig.connect(2)
        await rig.eventuallyConnected()
        OCLog.store.flush()

        let log = OCLog.store.logText()
        let counters = OCLog.store.counterValues()
        let text = log + counters.map(\.name).joined(separator: "\n")
        for secret in [
            "gateway.example", GatewayRig.sharedToken, GatewayRig.deviceToken, GatewayRig.requestId,
            deviceId, String(deviceId.prefix(8)), GatewayClient.defaultSessionKey
        ] {
            XCTAssertFalse(text.contains(secret), secret)
        }
        XCTAssertTrue(log.contains("gateway: Closed with 1012"), "the close code is there")
        let names = Set(counters.map(\.name))
        for counter: DiagnosticsCounter in [
            .pairingStarted, .pairingWaiting, .pairingDone, .gatewayConnects, .gatewayReconnects
        ] {
            XCTAssertTrue(names.contains(counter.rawValue), counter.rawValue)
        }
        XCTAssertTrue(names.contains("OpenClaw closes with 1012"))
    }
}
