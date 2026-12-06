// OpenVision OC - ClientHarness.swift
// One GatewayClient on a scripted transport, a test clock and a token store in memory, and the
// frames tests deliver to it: the recorded fixtures in Tests/Vectors/frames with the request id
// patched in, and chat frames built to order.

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

    /// Runs socket `index`'s handshake to hello-ok and returns the socket and the id of the
    /// client's `chat.history` request, unanswered.
    func connectHoldingHistory(
        _ index: Int,
        hello: (String) throws -> String = { try Frames.helloOk(id: $0) }
    ) async throws -> (ScriptedSocket, String) {
        let (socket, connect) = try await challenge(index)
        socket.deliver(try hello(connect.id))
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

/// Frames the gateway sends.
enum Frames {
    static func fixture(_ name: String) throws -> String {
        String(bytes: try Fixtures.data("frames/\(name)"), encoding: .utf8) ?? ""
    }

    static func challenge() throws -> String {
        try fixture("connect-challenge.json")
    }

    static func helloOk(id: String) throws -> String {
        try patched(fixture("hello-ok.json"), id: id)
    }

    /// hello-ok with its own auth and policy.
    static func helloOk(
        id: String,
        method: String,
        deviceToken: String?,
        maxPayload: Int = 26_214_400,
        tickIntervalMs: Int = 30_000
    ) -> String {
        var auth: [String: Any] = ["method": method, "role": "operator", "scopes": ["operator.read", "operator.write"]]
        auth["deviceToken"] = deviceToken
        let policy: [String: Any] = [
            "maxPayload": maxPayload,
            "maxBufferedBytes": 52_428_800,
            "tickIntervalMs": tickIntervalMs
        ]
        let payload: [String: Any] = [
            "type": "hello-ok",
            "protocol": 4,
            "server": ["version": "2026.11.3", "connId": "test-conn-1"],
            "auth": auth,
            "policy": policy
        ]
        return json(["type": "res", "id": id, "ok": true, "payload": payload])
    }

    /// A failed connect with this detail code.
    static func connectError(
        id: String,
        code: String,
        requestId: String? = nil,
        retryAfterMs: Int? = nil
    ) -> String {
        var details: [String: Any] = ["code": code]
        details["requestId"] = requestId
        var error: [String: Any] = ["code": "INVALID_REQUEST", "message": "refused", "details": details]
        error["retryAfterMs"] = retryAfterMs
        return json(["type": "res", "id": id, "ok": false, "error": error])
    }

    static func response(id: String, payload: [String: Any]) -> String {
        json(["type": "res", "id": id, "ok": true, "payload": payload])
    }

    static func errorResponse(id: String, code: String, message: String) -> String {
        json(["type": "res", "id": id, "ok": false, "error": ["code": code, "message": message]])
    }

    /// A `chat.history` reply.
    static func history(
        id: String,
        inFlight: (runId: String, text: String)? = nil,
        messages: [[String: Any]] = []
    ) -> String {
        var payload: [String: Any] = [
            "sessionKey": ClientHarness.session,
            "sessionId": "test-session-1",
            "messages": messages
        ]
        if let inFlight {
            payload["inFlightRun"] = ["runId": inFlight.runId, "text": inFlight.text]
        }
        return response(id: id, payload: payload)
    }

    /// An assistant message in `chat.history`, written by `runId`.
    static func assistantMessage(
        _ text: String,
        runId: String,
        messageId: String? = nil,
        truncated: Bool = false
    ) -> [String: Any] {
        var metadata: [String: Any] = ["runId": runId]
        metadata["id"] = messageId
        if truncated {
            metadata["truncated"] = true
        }
        return ["role": "assistant", "content": [["type": "text", "text": text]], "__openclaw": metadata]
    }

    static func tick(seq: Int) -> String {
        json(["type": "event", "event": "tick", "seq": seq, "payload": ["ts": 1_737_264_000_000]])
    }

    /// A `chat` event. `snapshot` is the delta's whole-message `message`.
    static func chat(
        seq: Int?,
        runId: String,
        state: String,
        deltaText: String? = nil,
        snapshot: String? = nil,
        replace: Bool = false,
        session: String = ClientHarness.session
    ) -> String {
        var payload: [String: Any] = ["runId": runId, "sessionKey": session, "state": state]
        payload["deltaText"] = deltaText
        if let snapshot {
            payload["message"] = ["role": "assistant", "content": [["type": "text", "text": snapshot]]]
        }
        if replace {
            payload["replace"] = true
        }
        var frame: [String: Any] = ["type": "event", "event": "chat", "payload": payload]
        frame["seq"] = seq
        return json(frame)
    }

    /// `text` with its top-level `id` replaced.
    static func patched(_ text: String, id: String) throws -> String {
        guard var frame = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
            throw ScriptError.missingFixture(text)
        }
        frame["id"] = id
        return json(frame)
    }

    static func json(_ object: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        return String(bytes: data, encoding: .utf8) ?? ""
    }
}
