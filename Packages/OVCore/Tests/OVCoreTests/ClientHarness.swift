// OpenVision OC - ClientHarness.swift
// One GatewayClient on a scripted transport, a test clock and a token store in memory, and the
// frames tests deliver to it: the recorded fixtures in Tests/Vectors/frames with the request id
// patched in. ScriptedFrames.swift builds the others to order.

import Foundation
@testable import OVCore
import Testing

struct ClientHarness {
    static let session = GatewayClient.defaultSessionKey
    static let gatewayToken = "test-gateway-token"
    static let deviceToken = DeviceToken(
        token: "test-device-token",
        role: "operator",
        scopes: ["operator.read", "operator.write"]
    )

    let clock = TestClock()
    let transport = ScriptedTransport()
    let store: MemoryTokenStore
    let identity: DeviceIdentity
    let client: GatewayClient
    let log: EventLog

    init(storedToken: DeviceToken? = nil, seed: UInt64 = 1) throws {
        store = MemoryTokenStore(token: storedToken)
        identity = try DeviceIdentity(rawPrivateKey: Data(repeating: 7, count: 32))
        let url = try #require(URL(string: "ws://127.0.0.1:18789"))
        client = GatewayClient(
            configuration: GatewayClient.Configuration(url: url, appVersion: "2.2.0-test", timeZone: "Asia/Kolkata"),
            identity: identity,
            tokenStore: store,
            transport: transport,
            clock: clock,
            random: SeededGenerator(seed: seed)
        )
        log = EventLog(client.events)
    }

    /// Delivers the challenge to socket `index` and returns the connect request it answers with.
    func challenge(_ index: Int) async throws -> (ScriptedSocket, SentRequest) {
        let socket = await transport.socket(index)
        socket.deliver(try Frames.challenge())
        let connect = try await socket.nextRequest()
        #expect(connect.method == GatewayMethod.connect)
        return (socket, connect)
    }

    /// Runs socket `index`'s handshake to hello-ok and answers the client's `chat.history` with
    /// `history`, or leaves it pending when nil. Returns the socket.
    @discardableResult
    func connect(
        _ index: Int,
        hello: (String) throws -> String = { try Frames.helloOk(id: $0) },
        history: ((String) throws -> String)? = { Frames.history(id: $0) }
    ) async throws -> ScriptedSocket {
        let (socket, historyId) = try await connectHoldingHistory(index, hello: hello)
        if let history {
            socket.deliver(try history(historyId))
        }
        return socket
    }

    /// Runs socket `index`'s handshake to hello-ok, answers the client's
    /// `sessions.messages.subscribe` with the recorded result, and returns the socket and the id of
    /// the client's `chat.history` request, unanswered. The client asks for history only after the
    /// subscription's answer, so the subscription's timeout is gone before tests count sleepers.
    func connectHoldingHistory(
        _ index: Int,
        hello: (String) throws -> String = { try Frames.helloOk(id: $0) }
    ) async throws -> (ScriptedSocket, String) {
        let (socket, connect) = try await challenge(index)
        socket.deliver(try hello(connect.id))
        let subscribe = try await socket.nextRequest()
        #expect(subscribe.method == GatewayMethod.sessionsMessagesSubscribe)
        #expect(subscribe.params["key"]?.string == Self.session)
        #expect(subscribe.params["subscriptionId"]?.string == GatewayClient.sessionSubscriptionId)
        // No narration mode: it would bring digests instead of whole messages.
        #expect(subscribe.params["mode"] == nil)
        socket.deliver(try Frames.subscribed(id: subscribe.id))
        let request = try await socket.nextRequest()
        #expect(request.method == GatewayMethod.chatHistory)
        #expect(request.params["sessionKey"]?.string == Self.session)
        return (socket, request.id)
    }

    /// Pairs and connects socket 0 with the shared token.
    @discardableResult
    func paired(history: ((String) throws -> String)? = { Frames.history(id: $0) }) async throws -> ScriptedSocket {
        await client.pair(gatewayToken: Self.gatewayToken)
        let socket = try await connect(0, history: history)
        _ = await log.next { event in
            if case .state(.connected) = event { true } else { false }
        }
        return socket
    }

    /// Advances past the next reconnect delay and returns it.
    @discardableResult
    func waitOutReconnect() async -> Int {
        let delayMs = await log.nextReconnectDelayMs()
        await clock.advance(by: .milliseconds(delayMs), afterSleepers: 1)
        return delayMs
    }

    /// Proves that the client opens no socket by itself from here: nothing is scheduled, and an
    /// hour on the clock opens nothing.
    func expectNoReconnect(sockets: Int, sourceLocation: SourceLocation = #_sourceLocation) async {
        #expect(await !client.hasScheduledConnect, sourceLocation: sourceLocation)
        clock.advance(by: .seconds(3_600))
        await Task.yield()
        #expect(transport.openCount == sockets, sourceLocation: sourceLocation)
        #expect(await !client.hasScheduledConnect, sourceLocation: sourceLocation)
    }
}

/// Recorded frames.
extension Frames {
    static func fixture(_ name: String) throws -> String {
        String(bytes: try Fixtures.data("frames/\(name)"), encoding: .utf8) ?? ""
    }

    static func challenge() throws -> String {
        try fixture("connect-challenge.json")
    }

    static func helloOk(id: String) throws -> String {
        try patched(fixture("hello-ok.json"), id: id)
    }

    static func subscribed(id: String) throws -> String {
        try patched(fixture("sessions-subscribe-result.json"), id: id)
    }

    /// `text` with its top-level `id` replaced.
    static func patched(_ text: String, id: String) throws -> String {
        guard var frame = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
            throw ScriptError.missingFixture(text)
        }
        frame["id"] = id
        return json(frame)
    }
}
