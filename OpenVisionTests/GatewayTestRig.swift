// OpenVision OC - GatewayTestRig.swift
// A GatewayService with a scripted gateway, a clock the tests move, a network and app lifecycle
// they control, and its own Keychain service (docs/fork/PLAN.md section 12, layer 2). The scripted
// transport, clock and frames are OVCore's, compiled from Packages/OVCore/Tests (project.yml).

import Combine
import OVCore
import Security
import Synchronization
import UIKit
import XCTest
@testable import OpenVision

@MainActor
final class FakeGatewaySettings: GatewaySettings {
    var gatewayAddress = ""
    var gatewaySessionKey = GatewayClient.defaultSessionKey
    private(set) var cleanups = 0

    func removeUpstreamGatewaySecrets() {
        cleanups += 1
    }
}

@MainActor
final class FakeNetwork: NetworkWatching {
    private var onChange: (@MainActor (Bool) -> Void)?

    func start(_ onChange: @escaping @MainActor (Bool) -> Void) {
        self.onChange = onChange
        onChange(true)
    }

    func set(_ isAvailable: Bool) {
        onChange?(isAvailable)
    }
}

/// A phone that hasn't been unlocked since it started, when `isLocked`.
final class KeychainLock: Sendable {
    private let state = Mutex(false)

    var isLocked: Bool {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }

    var status: @Sendable () -> OSStatus? {
        { [self] in isLocked ? errSecInteractionNotAllowed : nil }
    }
}

@MainActor
final class GatewayRig {
    static let address = "wss://gateway.example"
    static let sharedToken = "test-shared-token-7f3a"
    static let deviceToken = "test-device-token-91c4"
    static let requestId = "test-request-5d20"

    let settings = FakeGatewaySettings()
    let network = FakeNetwork()
    let notifications = NotificationCenter()
    let clock = TestClock()
    let transport = ScriptedTransport()
    let secrets: SecretStore
    let keys: DeviceKeyStore
    let service: GatewayService
    private(set) var replies: [GatewayReply] = []
    private var subscription: AnyCancellable?

    private let lock: KeychainLock

    /// While true, the Keychain refuses, as before the phone's first unlock.
    var isLocked: Bool {
        get { lock.isLocked }
        set { lock.isLocked = newValue }
    }

    init() {
        let lock = KeychainLock()
        self.lock = lock
        secrets = SecretStore(service: "test.gateway.\(UUID().uuidString)", refusal: lock.status)
        keys = DeviceKeyStore(store: secrets)
        service = GatewayService(GatewayEnvironment(
            settings: settings,
            keys: keys,
            transport: transport,
            clock: clock,
            network: network,
            notifications: notifications,
            isInBackground: { false },
            appVersion: "2.14.0"
        ))
        subscription = service.replies.sink { [weak self] in self?.replies.append($0) }
    }

    func tearDown() {
        service.pairingScreenClosed()
        secrets.deleteAll()
    }

    // MARK: - The app

    func savePairing() async throws {
        settings.gatewayAddress = Self.address
        _ = try keys.identity()
        try await keys.tokens(for: try ServeURL(Self.address)).saveDeviceToken(DeviceToken(
            token: Self.deviceToken, role: "operator", scopes: ["operator.read", "operator.write"]
        ))
    }

    func enterBackground() {
        notifications.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
    }

    func enterForeground() {
        notifications.post(name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    /// Waits for the main actor's state to catch up with the client.
    func eventually(
        _ what: String, file: StaticString = #filePath, line: UInt = #line, _ isTrue: () -> Bool
    ) async {
        for _ in 0..<2_000 {
            if isTrue() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("never happened: \(what)", file: file, line: line)
    }

    func eventuallyConnected(file: StaticString = #filePath, line: UInt = #line) async {
        await eventually("connected", file: file, line: line) { service.connectionState == .connected }
    }

    // MARK: - The gateway

    /// Sends socket `index` its challenge and returns the connect request that answers it.
    func challenge(_ index: Int) async throws -> (socket: ScriptedSocket, connect: SentRequest) {
        let socket = await transport.socket(index)
        socket.deliver(Frames.json([
            "type": "event",
            "event": "connect.challenge",
            "payload": ["nonce": "test-nonce-\(index)", "ts": 1_737_264_000_000]
        ]))
        let connect = try await socket.nextRequest()
        XCTAssertEqual(connect.method, "connect")
        return (socket, connect)
    }

    /// Takes socket `index` through hello-ok and answers the subscription and the history request
    /// that follow it.
    @discardableResult
    func connect(
        _ index: Int, inFlight: (runId: String, text: String)? = nil
    ) async throws -> ScriptedSocket {
        let (socket, others) = try await connectCollecting(index, inFlight: inFlight)
        XCTAssertEqual(others.map(\.method), [], "requests before chat.history")
        return socket
    }

    /// As `connect`, and returns the other requests the app sent before chat.history, such as a
    /// turn sent again: the client reads history only once the subscription is answered.
    func connectCollecting(
        _ index: Int, inFlight: (runId: String, text: String)? = nil
    ) async throws -> (socket: ScriptedSocket, others: [SentRequest]) {
        let (socket, connect) = try await challenge(index)
        let method = connect.params["auth"]?["token"] == nil ? "device-token" : "token"
        socket.deliver(Frames.helloOk(id: connect.id, method: method, deviceToken: Self.deviceToken))
        var others: [SentRequest] = []
        while true {
            let request = try await socket.nextRequest()
            switch request.method {
            case "sessions.messages.subscribe":
                XCTAssertNil(request.params["mode"], "no narration digests")
                socket.deliver(Frames.response(id: request.id, payload: ["subscribed": true]))
            case "chat.history":
                socket.deliver(Frames.history(id: request.id, inFlight: inFlight))
                return (socket, others)
            default:
                others.append(request)
            }
        }
    }

    /// Refuses socket `index`'s connect with this detail code.
    @discardableResult
    func refuse(_ index: Int, code: String, requestId: String? = nil) async throws -> SentRequest {
        let (socket, connect) = try await challenge(index)
        socket.deliver(Frames.connectError(id: connect.id, code: code, requestId: requestId))
        return connect
    }

    /// A paired app, started and connected on socket 0.
    func connected() async throws -> ScriptedSocket {
        try await savePairing()
        service.start()
        let socket = try await connect(0)
        await eventuallyConnected()
        return socket
    }

    /// Delivers an assistant `session.message` on `socket`.
    func deliverMessage(
        _ text: String, runId: String?, id: String, seq: Int, messageSeq: Int, on socket: ScriptedSocket
    ) {
        socket.deliver(Frames.sessionMessage(seq: seq, text: text, runId: runId, messageId: id, messageSeq: messageSeq))
    }

    /// Answers a chat.send.
    func accept(_ request: SentRequest, on socket: ScriptedSocket) {
        XCTAssertEqual(request.method, "chat.send")
        socket.deliver(Frames.response(id: request.id, payload: [
            "runId": request.params["idempotencyKey"]?.string ?? "", "status": "started"
        ]))
    }
}

extension GatewayClient.Reply {
    /// The reply with an ended run's shape left out, to compare with an expected one.
    var withoutShape: Self {
        if case .ended(let runId, let outcome, let text, _) = self {
            return .ended(runId: runId, outcome: outcome, text: text)
        }
        return self
    }
}
