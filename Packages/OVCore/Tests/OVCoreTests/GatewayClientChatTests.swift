// OpenVision OC - GatewayClientChatTests.swift
// GatewayClient's requests and replies (docs/fork/PLAN.md sections 6 and 12): chat.send and its
// lost ack, timeouts and limits, and chat.abort in GatewayClientRequestTests; chat events through
// the reducer, chat.history after a reconnect (live text wins, whichever arrives first), a run that
// ended during a drop, and frame seq gaps in GatewayClientChatTests. Nothing sleeps.

import Foundation
@testable import OVCore
import Testing

@Suite(.timeLimit(.minutes(1)))
struct GatewayClientRequestTests {
    private static let session = ClientHarness.session

    @Test("chat.send carries the turn's params and returns the ack")
    func sendCarriesTurn() async throws {
        let harness = try ClientHarness()
        let socket = try await harness.paired()
        let turn = ChatTurn(sessionKey: Self.session, message: "What's on today?", queueMode: .interrupt)
        let client = harness.client
        let pending = Task { try await client.send(turn) }
        let request = try await socket.nextRequest()
        #expect(request.method == GatewayMethod.chatSend)
        #expect(request.params["sessionKey"]?.string == Self.session)
        #expect(request.params["message"]?.string == "What's on today?")
        #expect(request.params["idempotencyKey"]?.string == turn.params.idempotencyKey)
        #expect(request.params["queueMode"]?.string == "interrupt")
        socket.deliver(try Frames.patched(Frames.fixture("chat-send-ack.json"), id: request.id))
        let ack = try #require(try await pending.value.ack)
        #expect(ack.runId == "test-run-1")
        #expect(ack.status == "started")
    }

    @Test("Requests before hello-ok fail with notConnected")
    func notConnected() async throws {
        let harness = try ClientHarness()
        await #expect(throws: GatewayClientError.notConnected) {
            try await harness.client.send(ChatTurn(sessionKey: Self.session, message: "Hello"))
        }
        await harness.client.pair(gatewayToken: ClientHarness.gatewayToken)
        _ = try await harness.challenge(0)
        await #expect(throws: GatewayClientError.notConnected) {
            try await harness.client.abort()
        }
    }

    @Test("A lost ack fails with connectionLost, and the resend carries the same idempotency key")
    func lostAck() async throws {
        let harness = try ClientHarness()
        let socket = try await harness.paired()
        let turn = ChatTurn(sessionKey: Self.session, message: "Hello")
        let client = harness.client
        let first = Task { try await client.send(turn) }
        let sent = try await socket.nextRequest()
        socket.drop()
        let result = await first.result
        #expect(throws: GatewayClientError.connectionLost) { try result.get() }

        await harness.waitOutReconnect()
        let next = try await harness.connect(1)
        let second = Task { try await client.send(turn) }
        let resent = try await next.nextRequest()
        #expect(resent.params["idempotencyKey"] == sent.params["idempotencyKey"])
        #expect(resent.id != sent.id)
        next.deliver(Frames.response(id: resent.id, payload: ["runId": "test-run-2", "status": "in_flight"]))
        #expect(try await second.value.ack?.status == "in_flight")
    }

    @Test("No reply in 30 s fails with timedOut")
    func requestTimeout() async throws {
        let harness = try ClientHarness()
        // The watchdog, the unanswered chat.history and chat.send each sleep 30 s.
        let socket = try await harness.paired(history: nil)
        let client = harness.client
        let pending = Task { try await client.send(ChatTurn(sessionKey: Self.session, message: "Hello")) }
        _ = try await socket.nextRequest()
        await harness.clock.advance(by: .seconds(30), afterSleepers: 3)
        let result = await pending.result
        #expect(throws: GatewayClientError.timedOut) { try result.get() }
    }

    @Test("A frame over maxPayload is refused before it's sent")
    func payloadTooLarge() async throws {
        let harness = try ClientHarness()
        await harness.client.pair(gatewayToken: ClientHarness.gatewayToken)
        let socket = try await harness.connect(0, hello: { id in
            Frames.helloOk(id: id, method: "token", deviceToken: "test-device-token", maxPayload: 300)
        })
        _ = await harness.log.next { event in
            if case .state(.connected) = event { true } else { false }
        }
        let message = String(repeating: "a", count: 400)
        let error = await #expect(throws: GatewayClientError.self) {
            try await harness.client.send(ChatTurn(sessionKey: Self.session, message: message))
        }
        guard case let .some(.payloadTooLarge(bytes, limit)) = error else {
            Issue.record("expected payloadTooLarge, got \(String(describing: error))")
            return
        }
        #expect(bytes > 400)
        #expect(limit == 300)
        // Only the connect, the subscription and chat.history went out.
        #expect(socket.sent.count == 3)
    }

    @Test("An error reply fails with its code and message")
    func requestFailed() async throws {
        let harness = try ClientHarness()
        let socket = try await harness.paired()
        let client = harness.client
        let pending = Task { try await client.history() }
        let request = try await socket.nextRequest()
        socket.deliver(Frames.errorResponse(id: request.id, code: "INVALID_REQUEST", message: "bad params"))
        let result = await pending.result
        #expect(throws: GatewayClientError.requestFailed(code: "INVALID_REQUEST", message: "bad params")) {
            try result.get()
        }
    }

    @Test("chat.abort sends the session and run, and returns the result")
    func abort() async throws {
        let harness = try ClientHarness()
        let socket = try await harness.paired()
        let client = harness.client
        let pending = Task { try await client.abort(runId: "test-run-1") }
        let request = try await socket.nextRequest()
        #expect(request.method == GatewayMethod.chatAbort)
        #expect(request.params == .object(["sessionKey": .string(Self.session), "runId": .string("test-run-1")]))
        socket.deliver(try Frames.patched(Frames.fixture("chat-abort-result.json"), id: request.id))
        let result = try await pending.value
        #expect(result.isOk)
        #expect(result.aborted)
        #expect(result.runIds == ["test-run-1"])
    }

    @Test("An ok ack for a retried send looks for the run's reply in history")
    func okAckRecovers() async throws {
        let harness = try ClientHarness()
        let socket = try await harness.paired()
        let client = harness.client
        let pending = Task { try await client.send(ChatTurn(sessionKey: Self.session, message: "Hello")) }
        let request = try await socket.nextRequest()
        socket.deliver(Frames.response(id: request.id, payload: ["runId": "test-run-2", "status": "ok"]))
        #expect(try await pending.value.ack?.status == "ok")
        let lookup = try await socket.nextRequest()
        #expect(lookup.method == GatewayMethod.chatHistory)
        socket.deliver(Frames.history(id: lookup.id, messages: [Frames.assistantMessage("Hi.", runId: "test-run-2")]))
        #expect(await harness.log.nextReply().withoutShape == .ended(runId: "test-run-2", outcome: .final, text: "Hi."))
    }

    @Test("A stop word's answer comes back stopped: no run is followed and nothing is looked up")
    func stopWordAnswer() async throws {
        let harness = try ClientHarness()
        let socket = try await harness.paired()
        let client = harness.client
        let pending = Task { try await client.send(ChatTurn(sessionKey: Self.session, message: "stop")) }
        let request = try await socket.nextRequest()
        let answer: [String: Any] = ["ok": true, "aborted": true, "runIds": ["test-run-1"]]
        socket.deliver(Frames.response(id: request.id, payload: answer))
        let reply = try await pending.value
        #expect(reply.ack == nil)
        #expect(reply.stopResult?.runIds == ["test-run-1"])
        // The next request out is the one asked for next, not a chat.history lookup.
        let next = Task { try await client.abort() }
        let abort = try await socket.nextRequest()
        #expect(abort.method == GatewayMethod.chatAbort)
        socket.deliver(try Frames.patched(Frames.fixture("chat-abort-result.json"), id: abort.id))
        _ = try await next.value
    }
}

@Suite(.timeLimit(.minutes(1)))
struct GatewayClientChatTests {
    /// Waits for `count` replies and returns them.
    private func replies(_ harness: ClientHarness, _ count: Int) async -> [GatewayClient.Reply] {
        var replies: [GatewayClient.Reply] = []
        for _ in 0..<count {
            replies.append(await harness.log.nextReply())
        }
        return replies
    }

    /// Connects, streams the start of test-run-1, drops the socket and waits out the reconnect.
    private func droppedMidReply(_ harness: ClientHarness, runId: String = "test-run-1") async throws {
        let socket = try await harness.paired()
        socket.deliver(Frames.chat(seq: 1, runId: runId, state: "delta", deltaText: "It is", snapshot: "It is"))
        #expect(await harness.log.nextReply() == .text(runId: runId, fullText: "It is"))
        socket.drop()
        await harness.waitOutReconnect()
    }

    @Test("A recorded run's frames become growing text, the gateway's retraction, and the whole answer")
    func runFromFrames() async throws {
        let harness = try ClientHarness()
        let socket = try await harness.paired()
        let frames = try JSONSerialization.jsonObject(with: Fixtures.data("frames/chat-run.json")) as? [[String: Any]]
        for frame in try #require(frames) {
            socket.deliver(Frames.json(frame))
        }
        var texts: [String] = []
        var reply = await harness.log.nextReply()
        while case let .text(runId, text) = reply {
            #expect(runId == "test-run-1")
            texts.append(text)
            reply = await harness.log.nextReply()
        }
        let answer = Fixtures.cannedAnswer
        #expect(reply.withoutShape == .ended(runId: "test-run-1", outcome: .final, text: answer))
        #expect(texts.count >= 4)
        #expect(texts.allSatisfy { answer.hasPrefix($0) })
        #expect(texts.suffix(2) == [answer, ""])
        // The socket stayed up: the recorded frame seq has no gap.
        guard case .connected = await harness.client.state else {
            Issue.record("the recorded frames closed the socket")
            return
        }
    }

    @Test("A recorded run whose last deltas never came ends with the final's content, and the log says so")
    func runCutShortFromFrames() async throws {
        let harness = try ClientHarness()
        let socket = try await harness.paired()
        let recorded = try JSONSerialization.jsonObject(with: Fixtures.data("frames/chat-run.json"))
        var frames = try #require(recorded as? [[String: Any]])
        // The gateway's throttle can leave a reply's last words unsent (build 4.1's log): leave out
        // the last five words' deltas, and number the frames as one socket would have sent them.
        let words = frames.indices.filter { index in
            let payload = frames[index]["payload"] as? [String: Any]
            return payload?["state"] as? String == "delta" && !((payload?["deltaText"] as? String) ?? "").isEmpty
        }
        for index in words.suffix(5).reversed() {
            frames.remove(at: index)
        }
        let firstSeq = try #require(frames.first?["seq"] as? Int)
        for index in frames.indices {
            frames[index]["seq"] = firstSeq + index
        }
        for frame in frames {
            socket.deliver(Frames.json(frame))
        }
        var streamed = ""
        var reply = await harness.log.nextReply()
        while case let .text(_, text) = reply {
            streamed = text.isEmpty ? streamed : text
            reply = await harness.log.nextReply()
        }
        let answer = Fixtures.cannedAnswer
        #expect(reply.withoutShape == .ended(runId: "test-run-1", outcome: .final, text: answer))
        #expect(streamed.count < answer.count)
        let note = "; took the content, \(streamed.count) characters had streamed"
        #expect(reply.shape?.description.hasSuffix(note) == true)
    }

    @Test("After a drop, history's run is adopted first and live frames finish it, nothing doubled")
    func reconnectHistoryFirst() async throws {
        let harness = try ClientHarness()
        try await droppedMidReply(harness)
        let (next, historyId) = try await harness.connectHoldingHistory(1)
        next.deliver(Frames.history(id: historyId, inFlight: ("test-run-1", "It is 9.30")))
        let snapshot = "It is 9.30 in"
        next.deliver(Frames.chat(seq: 1, runId: "test-run-1", state: "delta", deltaText: " in", snapshot: snapshot))
        next.deliver(Frames.chat(seq: 2, runId: "test-run-1", state: "delta", deltaText: " Chennai."))
        next.deliver(Frames.chat(seq: 3, runId: "test-run-1", state: "final", snapshot: "It is 9.30 in Chennai."))
        #expect(await replies(harness, 4).map(\.withoutShape) == [
            .text(runId: "test-run-1", fullText: "It is 9.30"),
            .text(runId: "test-run-1", fullText: "It is 9.30 in"),
            .text(runId: "test-run-1", fullText: "It is 9.30 in Chennai."),
            .ended(runId: "test-run-1", outcome: .final, text: "It is 9.30 in Chennai.")
        ])
    }

    @Test("After a drop, live text wins over a history run that's ahead of it")
    func reconnectLiveFirst() async throws {
        let harness = try ClientHarness()
        try await droppedMidReply(harness)
        let (next, historyId) = try await harness.connectHoldingHistory(1)
        // The socket's first frame of the run carries the whole message; the history reply, read
        // later from the run's buffer, is already ahead of it.
        let snapshot = "It is 9.30 in"
        next.deliver(Frames.chat(seq: 1, runId: "test-run-1", state: "delta", deltaText: " in", snapshot: snapshot))
        next.deliver(Frames.history(id: historyId, inFlight: ("test-run-1", "It is 9.30 in Chen")))
        next.deliver(Frames.chat(seq: 2, runId: "test-run-1", state: "delta", deltaText: " Chennai."))
        next.deliver(Frames.chat(seq: 3, runId: "test-run-1", state: "final"))
        #expect(await replies(harness, 3).map(\.withoutShape) == [
            .text(runId: "test-run-1", fullText: "It is 9.30 in"),
            .text(runId: "test-run-1", fullText: "It is 9.30 in Chennai."),
            .ended(runId: "test-run-1", outcome: .final, text: "It is 9.30 in Chennai.")
        ])
    }

    @Test("An append without a baseline fetches chat.history once and adopts its run")
    func baselineFetchedOnce() async throws {
        let harness = try ClientHarness()
        let socket = try await harness.paired()
        socket.deliver(Frames.chat(seq: 1, runId: "test-run-1", state: "delta", deltaText: " 9.30"))
        let baseline = try await socket.nextRequest()
        #expect(baseline.method == GatewayMethod.chatHistory)
        socket.deliver(Frames.chat(seq: 2, runId: "test-run-1", state: "delta", deltaText: " in"))
        socket.deliver(Frames.history(id: baseline.id, inFlight: ("test-run-1", "It is 9.30 in")))
        socket.deliver(Frames.chat(seq: 3, runId: "test-run-1", state: "delta", deltaText: " Chennai."))
        #expect(await replies(harness, 2).map(\.withoutShape) == [
            .text(runId: "test-run-1", fullText: "It is 9.30 in"),
            .text(runId: "test-run-1", fullText: "It is 9.30 in Chennai.")
        ])
        // A request now goes out after any second baseline request would have.
        let client = harness.client
        let pending = Task { try await client.history(limit: 1) }
        let last = try await socket.nextRequest()
        #expect(last.params["limit"]?.number == 1)
        socket.deliver(Frames.history(id: last.id))
        _ = try await pending.value
    }

    @Test("A run that ended during the drop ends with its reply from history, matched by run id")
    func endedDuringDrop() async throws {
        let harness = try ClientHarness()
        let socket = try await harness.paired()
        let client = harness.client
        let pending = Task { try await client.send(ChatTurn(sessionKey: ClientHarness.session, message: "Today?")) }
        let request = try await socket.nextRequest()
        socket.deliver(Frames.response(id: request.id, payload: ["runId": "test-run-2", "status": "started"]))
        _ = try await pending.value
        socket.deliver(Frames.chat(seq: 1, runId: "test-run-2", state: "delta", deltaText: "Two", snapshot: "Two"))
        #expect(await harness.log.nextReply() == .text(runId: "test-run-2", fullText: "Two"))
        socket.drop()
        await harness.waitOutReconnect()
        let messages: [[String: Any]] = [
            ["role": "user", "content": "Today?"],
            Frames.assistantMessage("Two meetings.", runId: "test-run-1"),
            Frames.assistantMessage("Two meetings: standup at 10", runId: "test-run-2", messageId: "m-1"),
            Frames.assistantMessage("Two meetings: standup at 10", runId: "test-run-2", messageId: "m-1"),
            Frames.assistantMessage("and lunch at 1.", runId: "test-run-2", messageId: "m-2")
        ]
        try await harness.connect(1, history: { id in Frames.history(id: id, messages: messages) })
        #expect(await harness.log.nextReply().withoutShape == .ended(
            runId: "test-run-2",
            outcome: .final,
            text: "Two meetings: standup at 10\n\nand lunch at 1."
        ))
    }

    @Test("A run in neither history nor flight is looked for once more, then ends as unavailable")
    func replyUnavailable() async throws {
        let harness = try ClientHarness()
        try await droppedMidReply(harness, runId: "test-run-2")
        let next = try await harness.connect(1)
        await harness.clock.sleeper(lasting: GatewayClient.recheckDelay)
        harness.clock.advance(by: GatewayClient.recheckDelay)
        let recheck = try await next.nextRequest()
        #expect(recheck.method == GatewayMethod.chatHistory)
        next.deliver(Frames.history(id: recheck.id, messages: [Frames.assistantMessage("Other.", runId: "test-run-1")]))
        #expect(await harness.log.nextReply().withoutShape == .ended(
            runId: "test-run-2",
            outcome: .error(message: GatewayClient.replyUnavailable),
            text: ""
        ))
    }

    @Test("A live final before the recheck ends the run, and the recheck asks nothing")
    func liveFinalBeforeRecheck() async throws {
        let harness = try ClientHarness()
        try await droppedMidReply(harness, runId: "test-run-2")
        let next = try await harness.connect(1)
        await harness.clock.sleeper(lasting: GatewayClient.recheckDelay)
        next.deliver(Frames.chat(seq: 1, runId: "test-run-2", state: "final", snapshot: "Two meetings."))
        #expect(await harness.log.nextReply().withoutShape == .ended(runId: "test-run-2", outcome: .final, text: "Two meetings."))
        harness.clock.advance(by: GatewayClient.recheckDelay)
        let client = harness.client
        let pending = Task { try await client.history(limit: 1) }
        let last = try await next.nextRequest()
        #expect(last.params["limit"]?.number == 1)
        next.deliver(Frames.history(id: last.id))
        _ = try await pending.value
        #expect(harness.log.replies.count == 2)
    }

    // MARK: Frame sequence

    @Test("A gap in the frame seq closes 4000 and reconnects")
    func seqGap() async throws {
        let harness = try ClientHarness()
        let socket = try await harness.paired()
        socket.deliver(Frames.tick(seq: 5))
        socket.deliver(Frames.chat(seq: 6, runId: "test-run-1", state: "delta", deltaText: "It", snapshot: "It"))
        _ = await harness.log.nextReply()
        #expect(socket.clientClose == nil)
        socket.deliver(Frames.tick(seq: 8))
        #expect(await socket.clientClosed() == GatewaySocketClosed(code: 4000, reason: "event sequence gap"))
        await harness.waitOutReconnect()
        _ = await harness.transport.socket(1)
    }

    @Test("A run's last event across a gap still ends it before the reconnect")
    func terminalEventAcrossGap() async throws {
        let harness = try ClientHarness()
        let socket = try await harness.paired()
        socket.deliver(Frames.chat(seq: 1, runId: "test-run-1", state: "delta", deltaText: "It", snapshot: "It"))
        socket.deliver(Frames.chat(seq: 3, runId: "test-run-1", state: "final", snapshot: "It is."))
        #expect(await replies(harness, 2).map(\.withoutShape) == [
            .text(runId: "test-run-1", fullText: "It"),
            .ended(runId: "test-run-1", outcome: .final, text: "It is.")
        ])
        #expect(await socket.clientClosed() == GatewaySocketClosed(code: 4000, reason: "event sequence gap"))
    }

    // MARK: Recovering a reply from a page

    @Test("A page's reply joins the run's assistant messages, once each, without stream segments")
    func pageReply() throws {
        let json = """
        {"messages": [
          {"role": "user", "content": "Plan my day", "__openclaw": {"runId": "test-run-1"}},
          {"role": "assistant", "content": [{"type": "text", "text": "First.\\n"}],
           "__openclaw": {"runId": "test-run-1", "id": "m-1"}},
          {"role": "assistant", "content": "partial", "openclawStreamFallback": {"source": "segment"},
           "__openclaw": {"runId": "test-run-1"}},
          {"role": "assistant", "content": [{"type": "text", "text": "First.\\n"}],
           "__openclaw": {"runId": "test-run-1", "id": "m-1"}},
          {"role": "assistant", "content": "Second.", "__openclaw": {"runId": "test-run-1", "id": "m-2"}},
          {"role": "assistant", "content": "Elsewhere.", "__openclaw": {"runId": "test-run-9"}}
        ]}
        """
        let page = try JSONDecoder().decode(ChatHistoryPage.self, from: Data(json.utf8))
        #expect(page.reply(forRun: "test-run-1") == .text("First.\n\nSecond."))
        #expect(page.reply(forRun: "test-run-3") == .notFound)
        #expect(page.messages[1].messageId == "m-1")
        #expect(page.messages[2].isStreamSegment)
    }

    @Test("A truncated message makes the page's reply incomplete")
    func pageReplyTruncated() throws {
        let json = """
        {"messages": [
          {"role": "assistant", "content": "[too long]",
           "__openclaw": {"runId": "test-run-1", "id": "m-1", "truncated": true}}
        ]}
        """
        let page = try JSONDecoder().decode(ChatHistoryPage.self, from: Data(json.utf8))
        #expect(page.reply(forRun: "test-run-1") == .truncated)
    }
}
