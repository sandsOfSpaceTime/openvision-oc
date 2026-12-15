// OpenVision OC - PairingFlowTests.swift
// Pairing step by step against a scripted gateway (docs/fork/PLAN.md sections 6 and 12): asking,
// waiting, approval, a replaced request, refusals, and the shared token gone afterwards.

import OVCore
import XCTest
@testable import OpenVision

@MainActor
final class PairingFlowTests: XCTestCase {
    private var rig: GatewayRig!
    private var flow: PairingFlow!

    override func setUp() async throws {
        rig = GatewayRig()
        flow = PairingFlow(gateway: rig.service)
    }

    override func tearDown() async throws {
        flow.close()
        rig.tearDown()
    }

    private func begin() {
        flow.begin(address: GatewayRig.address, gatewayToken: " \(GatewayRig.sharedToken)\n")
    }

    /// Gets as far as the waiting screen.
    private func beginAndWait() async throws {
        begin()
        try await rig.refuse(0, code: "PAIRING_REQUIRED", requestId: GatewayRig.requestId)
        await rig.eventually("waiting") { flow.step == .waiting(requestId: GatewayRig.requestId) }
    }

    func testWhatWasTypedIsChecked() {
        for address in ["https://gateway.example", "ws://gateway.example", "gateway.example", ""] {
            flow.begin(address: address, gatewayToken: GatewayRig.sharedToken)
            guard case .details(.some) = flow.step else { return XCTFail("\(address): \(flow.step)") }
        }
        flow.begin(address: GatewayRig.address, gatewayToken: "  ")
        XCTAssertEqual(flow.step, .details(problem: "Enter the gateway's shared token."))
        XCTAssertEqual(rig.transport.openCount, 0)
    }

    func testPairing() async throws {
        begin()
        XCTAssertEqual(flow.step, .connecting(trouble: nil))
        let first = try await rig.refuse(0, code: "PAIRING_REQUIRED", requestId: GatewayRig.requestId)
        XCTAssertEqual(first.params["auth"]?["token"]?.string, GatewayRig.sharedToken)
        XCTAssertEqual(first.params["scopes"]?.strings?.sorted(), ["operator.read", "operator.write"])
        await rig.eventually("waiting") { flow.step == .waiting(requestId: GatewayRig.requestId) }
        XCTAssertFalse(rig.service.isPaired)

        // It asks again every 3 s until you approve.
        await rig.clock.sleeper(lasting: .seconds(3))
        rig.clock.advance(by: .seconds(3))
        try await rig.refuse(1, code: "PAIRING_REQUIRED", requestId: GatewayRig.requestId)
        await rig.clock.sleeper(lasting: .seconds(3))
        XCTAssertEqual(flow.step, .waiting(requestId: GatewayRig.requestId))
        rig.clock.advance(by: .seconds(3))
        let socket = try await rig.connect(2)
        await rig.eventually("paired") { flow.step == .paired }
        await rig.eventually("the token is saved") { rig.service.isPaired }
        XCTAssertFalse(rig.service.isPairing)
        XCTAssertEqual(rig.settings.gatewayAddress, GatewayRig.address)

        // From now on only the device token is used; the shared one is gone.
        socket.drop()
        await rig.eventually("reconnecting") { rig.service.connectionState.isAttempting }
        rig.clock.advance(by: .seconds(60))
        let (_, reconnect) = try await rig.challenge(3)
        XCTAssertEqual(reconnect.params["auth"]?["deviceToken"]?.string, GatewayRig.deviceToken)
        XCTAssertNil(reconnect.params["auth"]?["token"])
    }

    func testTheSharedTokenIsNeverSaved() async throws {
        begin()
        try await rig.connect(0)
        await rig.eventually("the token is saved") { rig.service.isPaired }
        let accounts = rig.secrets.accessibilityByAccount().keys
        XCTAssertEqual(accounts.count, 2, "the device key and the device token")
        for account in accounts {
            guard case .value(let data) = rig.secrets.read(account) else { return XCTFail(account) }
            XCTAssertNil(data.range(of: Data(GatewayRig.sharedToken.utf8)), account)
        }
    }

    func testAReplacedRequestWaitsForYou() async throws {
        try await beginAndWait()
        await rig.clock.sleeper(lasting: .seconds(3))
        rig.clock.advance(by: .seconds(3))
        try await rig.refuse(1, code: "PAIRING_REQUIRED", requestId: "test-request-2")
        await rig.eventually("new request") { flow.step == .newRequest(requestId: "test-request-2") }

        // Nothing happens by itself, not even after a trip to the background.
        rig.enterBackground()
        rig.enterForeground()
        await rig.service.settled()
        rig.clock.advance(by: .seconds(60))
        XCTAssertEqual(rig.transport.openCount, 2)

        flow.waitForNewRequest()
        await rig.eventually("waiting again") { flow.step == .waiting(requestId: "test-request-2") }
        await rig.clock.sleeper(lasting: .seconds(3))
        rig.clock.advance(by: .seconds(3))
        try await rig.connect(2)
        await rig.eventually("paired") { flow.step == .paired }
    }

    func testAWrongTokenStops() async throws {
        begin()
        try await rig.refuse(0, code: "AUTH_TOKEN_MISMATCH")
        let problem = ConnectStopReason.gatewayTokenWrong.spokenMessage
        await rig.eventually("refused") { flow.step == .details(problem: problem) }
        XCTAssertFalse(rig.service.isPairing)
        rig.clock.advance(by: .seconds(600))
        XCTAssertEqual(rig.transport.openCount, 1, "no second try with a wrong token")
        XCTAssertEqual(rig.settings.gatewayAddress, "", "a failed pairing changes no setting")
    }

    func testApprovingWhileTheAppIsInTheBackground() async throws {
        try await beginAndWait()
        rig.enterBackground()
        await rig.service.settled()
        rig.clock.advance(by: .seconds(60))
        XCTAssertEqual(rig.transport.openCount, 1, "no polling in the background")
        XCTAssertEqual(flow.step, .waiting(requestId: GatewayRig.requestId))

        rig.enterForeground()
        let (socket, connect) = try await rig.challenge(1)
        XCTAssertEqual(connect.params["auth"]?["token"]?.string, GatewayRig.sharedToken, "still held")
        socket.deliver(Frames.helloOk(id: connect.id, method: "token", deviceToken: GatewayRig.deviceToken))
        await rig.eventually("paired") { flow.step == .paired }
    }

    func testClosingTheScreenEndsPairing() async throws {
        try await beginAndWait()
        flow.close()
        await rig.service.settled()
        XCTAssertFalse(rig.service.isPairing)
        XCTAssertEqual(rig.service.connectionState, .disconnected)
        rig.clock.advance(by: .seconds(60))
        XCTAssertEqual(rig.transport.openCount, 1)
    }

    func testCancellingGoesBackToTheOldPairing() async throws {
        let old = try await rig.connected()
        flow.begin(address: "wss://mistyped.example", gatewayToken: GatewayRig.sharedToken)
        let closed = await old.clientClosed()
        XCTAssertEqual(closed.code, GatewayCloseCode.normal)
        _ = await rig.transport.socket(1)
        flow.close()
        try await rig.connect(2)
        await rig.eventuallyConnected()
        XCTAssertEqual(rig.settings.gatewayAddress, GatewayRig.address)
    }

    func testWhyItCantConnect() {
        let ingress = GatewaySocketClosed(code: 1008, reason: "gateway ingress attribution required")
        XCTAssertTrue(PairingFlow.trouble(ingress).contains("gateway.trustedProxies"))
        let untrusted = GatewaySocketClosed.upgradeRefused(status: 403)
        XCTAssertEqual(PairingFlow.trouble(untrusted), PairingFlow.trouble(ingress))
        XCTAssertTrue(PairingFlow.trouble(.upgradeRefused(status: 502)).contains("OpenClaw is running"))
        let offline = GatewaySocketClosed(code: GatewaySocketClosed.abnormalClosure, reason: "")
        XCTAssertTrue(PairingFlow.trouble(offline).contains("Tailscale"))
        let other = PairingFlow.trouble(GatewaySocketClosed(code: 1012, reason: "secret detail"))
        XCTAssertTrue(other.contains("1012"))
        XCTAssertFalse(other.contains("secret"))
    }

    func testTheApproveCommand() {
        XCTAssertEqual(
            ApproveCommand.text(requestId: "r-1"), "docker exec \"$OC\" openclaw devices approve r-1"
        )
        XCTAssertEqual(ApproveCommand.text(requestId: nil), "docker exec \"$OC\" openclaw devices list")
    }
}
