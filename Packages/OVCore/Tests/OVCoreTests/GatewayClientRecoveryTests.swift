// OpenVision OC - GatewayClientRecoveryTests.swift
// Replies and messages the live stream didn't show (docs/fork/DECISIONS.md 91 to 93), driven by
// frames the contract test recorded from OpenClaw 2026.11.3 (Tests/Vectors/frames): a reply cut
// short in chat.history fetched whole, paging back, the reasons a reply is unavailable, a run that
// left nothing, message-tool replies live and after a reconnect, session messages cut short, and
// the reconcile after a history reset into a new session. Nothing sleeps.

import Foundation
@testable import OVCore
import Testing

@Suite(.timeLimit(.minutes(1)))
struct GatewayClientRecoveryTests {
    private static let session = ClientHarness.session

    // MARK: A reply cut short

    @Test("A reply cut short in chat.history is fetched whole with chat.message.get, and ends once")
    func truncatedReplyFetchedWhole() async throws {
        let harness = try ClientHarness()
        let page = try Frames.object("chat-history-truncated.json")
        // The first page ends before the reply, as when the reply finished while the app was away.
        try await harness.droppedWhileFollowing(runId: "test-run-6", first: { id in
            Frames.reply(page, id: id, keeping: { Frames.seq(of: $0) < 17 })
        })
        let next = try await harness.connect(1, history: { Frames.reply(page, id: $0) })
        let lookup = try await next.nextRequest()
        #expect(lookup.method == GatewayMethod.chatHistory)
        #expect(lookup.params["limit"]?.number == Double(GatewayClient.recoveryPageSize))
        #expect(lookup.params["offset"] == nil)
        next.deliver(Frames.reply(page, id: lookup.id))
        let get = try await next.nextRequest()
        #expect(get.method == GatewayMethod.chatMessageGet)
        #expect(get.params == .object([
            "sessionKey": .string(Self.session),
            "messageId": .string("test-message-17")
        ]))
        let whole = try Frames.object("chat-message-get.json")
        next.deliver(Frames.reply(whole, id: get.id))
        let text = try Frames.text(of: Frames.messageOf(whole))
        #expect(text.count == 9_626)
        let reply = await harness.log.nextReply()
        #expect(reply.withoutShape == .ended(runId: "test-run-6", outcome: .final, text: text))
        guard case let .history(shapes, fetchedWhole) = reply.shape?.source else {
            Issue.record("expected a reply from history, got \(String(describing: reply.shape))")
            return
        }
        #expect(fetchedWhole == 1)
        #expect(shapes.map(\.description) == [
            "role assistant, text from content, content [text 9626], display none, truncated no"
        ])
        try await harness.expectNoMoreReplies(socket: next, count: 2)
    }

    @Test("In a long session, recovery stops at the page that holds the run's turn (build 4.1's D13 and D27)")
    func recoveryStopsAtTheTurn() async throws {
        let harness = try ClientHarness()
        // The recorded page, as if older history went on for more than 10 pages.
        var page = try Frames.object("chat-history-truncated.json")
        var payload = try Frames.dictionary(page["payload"])
        payload["hasMore"] = true
        payload["nextOffset"] = 17
        page["payload"] = payload
        try await harness.droppedWhileFollowing(runId: "test-run-6", first: { id in
            Frames.reply(page, id: id, keeping: { Frames.seq(of: $0) < 17 })
        })
        let next = try await harness.connect(1, history: { Frames.reply(page, id: $0) })
        let lookup = try await next.nextRequest()
        #expect(lookup.method == GatewayMethod.chatHistory)
        #expect(lookup.params["offset"] == nil)
        next.deliver(Frames.reply(page, id: lookup.id))
        // The run's turn is on this page, so nothing older is read: the cut reply is fetched whole.
        let get = try await next.nextRequest()
        #expect(get.method == GatewayMethod.chatMessageGet)
        let whole = try Frames.object("chat-message-get.json")
        next.deliver(Frames.reply(whole, id: get.id))
        let reply = await harness.log.nextReply()
        #expect(reply.withoutShape == .ended(
            runId: "test-run-6",
            outcome: .final,
            text: try Frames.text(of: Frames.messageOf(whole))
        ))
        #expect(reply.shape?.description.hasSuffix("fetched whole 1") == true)
        try await harness.expectNoMoreReplies(socket: next, count: 2)
    }

    @Test("Recovery pages back with offset until hasMore is false, and joins the run's messages oldest first")
    func recoveryPagesBack() async throws {
        let harness = try ClientHarness()
        try await harness.droppedWhileFollowing(runId: "test-run-2")
        let newest: [[String: Any]] = [Frames.message("Part two.", runId: "test-run-2", id: "m-2", seq: 3)]
        let older: [[String: Any]] = [
            Frames.turn(runId: "test-run-2", seq: 1),
            Frames.message("Part one.", runId: "test-run-2", id: "m-1", seq: 2)
        ]
        let next = try await harness.connect(1, history: { id in
            Frames.page(id: id, messages: newest, hasMore: true, nextOffset: 2)
        })
        let first = try await next.nextRequest()
        #expect(first.params["offset"] == nil)
        next.deliver(Frames.page(id: first.id, messages: newest, hasMore: true, nextOffset: 2))
        let second = try await next.nextRequest()
        #expect(second.method == GatewayMethod.chatHistory)
        #expect(second.params["offset"]?.number == 2)
        next.deliver(Frames.page(id: second.id, messages: older))
        #expect(await harness.log.nextReply().withoutShape == .ended(
            runId: "test-run-2",
            outcome: .final,
            text: "Part one.\n\nPart two."
        ))
    }

    @Test("A session that changes between pages makes the reply unavailable, and says why")
    func sessionChangedWhilePaging() async throws {
        let harness = try ClientHarness()
        try await harness.droppedWhileFollowing(runId: "test-run-2")
        let newest: [[String: Any]] = [Frames.message("Part two.", runId: "test-run-2", id: "m-2", seq: 3)]
        let next = try await harness.connect(1, history: { id in
            Frames.page(id: id, messages: newest, hasMore: true, nextOffset: 1)
        })
        let first = try await next.nextRequest()
        next.deliver(Frames.page(id: first.id, messages: newest, hasMore: true, nextOffset: 1))
        let second = try await next.nextRequest()
        next.deliver(Frames.page(id: second.id, sessionId: "test-session-2", messages: []))
        let reply = await harness.log.nextReply()
        #expect(reply.withoutShape == .ended(
            runId: "test-run-2",
            outcome: .error(message: GatewayClient.replyUnavailable),
            text: ""
        ))
        #expect(reply.shape?.source == .unavailable(reason: "session-changed"))
        #expect(reply.shape?.description == "unavailable: session-changed")
    }

    @Test("A cut message chat.message.get can't give whole makes the reply unavailable")
    func wholeMessageUnavailable() async throws {
        let harness = try ClientHarness()
        let page = try Frames.object("chat-history-truncated.json")
        try await harness.droppedWhileFollowing(runId: "test-run-6", first: { id in
            Frames.reply(page, id: id, keeping: { Frames.seq(of: $0) < 17 })
        })
        let next = try await harness.connect(1, history: { Frames.reply(page, id: $0) })
        let lookup = try await next.nextRequest()
        next.deliver(Frames.reply(page, id: lookup.id))
        let get = try await next.nextRequest()
        next.deliver(Frames.response(id: get.id, payload: ["ok": false, "unavailableReason": "not_visible"]))
        let reply = await harness.log.nextReply()
        #expect(reply.withoutShape == .ended(
            runId: "test-run-6",
            outcome: .error(message: GatewayClient.replyUnavailable),
            text: ""
        ))
        #expect(reply.shape?.source == .unavailable(reason: "full-message-unavailable"))
    }

    // MARK: A run that left nothing

    @Test("A run whose turn is in history but left no text ends empty after the recheck, unanswered")
    func turnWithoutReplyIsUnanswered() async throws {
        let harness = try ClientHarness()
        try await harness.droppedWhileFollowing(runId: "test-run-2")
        let messages: [[String: Any]] = [
            Frames.turn(runId: "test-run-2", seq: 1),
            // A tool call has no text: the run ran, and left nothing to show.
            Frames.toolCall(runId: "test-run-2", id: "m-1", seq: 2)
        ]
        let next = try await harness.connect(1, history: { Frames.page(id: $0, messages: messages) })
        await harness.clock.sleeper(lasting: GatewayClient.recheckDelay)
        harness.clock.advance(by: GatewayClient.recheckDelay)
        let recheck = try await next.nextRequest()
        #expect(recheck.method == GatewayMethod.chatHistory)
        next.deliver(Frames.page(id: recheck.id, messages: messages))
        #expect(await harness.log.nextReply().withoutShape == .ended(runId: "test-run-2", outcome: .final, text: ""))
        #expect(await harness.log.nextReply() == .unanswered(runId: "test-run-2"))
    }

    @Test("A live final with no text looks at history once, and says the run left nothing")
    func emptyFinalUnanswered() async throws {
        let harness = try ClientHarness()
        let socket = try await harness.paired()
        socket.deliver(Frames.chat(seq: 1, runId: "test-run-1", state: "final"))
        #expect(await harness.log.nextReply().withoutShape == .ended(runId: "test-run-1", outcome: .final, text: ""))
        await harness.clock.sleeper(lasting: GatewayClient.recheckDelay)
        harness.clock.advance(by: GatewayClient.recheckDelay)
        let look = try await socket.nextRequest()
        #expect(look.method == GatewayMethod.chatHistory)
        socket.deliver(Frames.page(id: look.id, messages: [Frames.turn(runId: "test-run-1", seq: 1)]))
        #expect(await harness.log.nextReply() == .unanswered(runId: "test-run-1"))
    }

}

/// Session messages: message-tool replies live and after a reconnect, messages cut short, the
/// reconcile after a history reset, and the subscription.
@Suite(.timeLimit(.minutes(1)))
struct GatewaySessionMessageTests {
    private static let session = ClientHarness.session

    // MARK: Message-tool replies

    @Test("A recorded message-tool run: its message shows once, the empty final ends it, the look adds nothing")
    func messageToolLive() async throws {
        let harness = try ClientHarness()
        let socket = try await harness.paired()
        let frames = try Frames.list(Frames.object("message-tool-run.json")["silent"])
        let client = harness.client
        let pending = Task { try await client.send(ChatTurn(sessionKey: Self.session, message: "Haiku, please.")) }
        let send = try await socket.nextRequest()
        socket.deliver(Frames.reply(frames[0], id: send.id))
        _ = try await pending.value
        for frame in frames.dropFirst() {
            socket.deliver(Frames.json(frame))
        }
        let haiku = try Frames.sessionMessageText(in: frames, id: "test-message-4")
        #expect(haiku.split(separator: "\n").count == 3)
        let shown = await harness.nextSessionMessage()
        #expect(shown?.withoutShape == ChatSessionMessage(
            messageId: "test-message-4",
            runId: "test-run-1",
            seq: 22,
            text: haiku
        ))
        #expect(shown?.shape?.description
            == "role assistant, text from content, content [text 71], display none, truncated no")
        let ended = await harness.log.nextReply()
        #expect(ended.withoutShape == .ended(runId: "test-run-1", outcome: .final, text: ""))
        #expect(ended.shape == ChatReplyShape(source: .event(nil)))
        await harness.clock.sleeper(lasting: GatewayClient.recheckDelay)
        harness.clock.advance(by: GatewayClient.recheckDelay)
        let look = try await socket.nextRequest()
        #expect(look.method == GatewayMethod.chatHistory)
        socket.deliver(Frames.page(id: look.id, messages: [
            Frames.turn(runId: "test-run-1", seq: 18),
            Frames.message(haiku, runId: "test-run-1", id: "test-message-4", seq: 22)
        ]))
        try await harness.expectNoMoreReplies(socket: socket, count: 2)
    }

    @Test("A recorded message-tool run that sends twice shows both messages, once each")
    func messageToolFollowup() async throws {
        let harness = try ClientHarness()
        let socket = try await harness.paired()
        let frames = try Frames.list(Frames.object("message-tool-run.json")["followup"])
        let client = harness.client
        let pending = Task { try await client.send(ChatTurn(sessionKey: Self.session, message: "Haiku, please.")) }
        let send = try await socket.nextRequest()
        socket.deliver(Frames.reply(frames[0], id: send.id))
        _ = try await pending.value
        for frame in frames.dropFirst() {
            socket.deliver(Frames.json(frame))
        }
        let first = await harness.nextSessionMessage()
        let second = await harness.nextSessionMessage()
        #expect(first?.messageId == "test-message-8")
        #expect(first?.text == (try Frames.sessionMessageText(in: frames, id: "test-message-8")))
        #expect(second?.messageId == "test-message-9")
        #expect(second?.text == (try Frames.sessionMessageText(in: frames, id: "test-message-9")))
        #expect(await harness.log.nextReply().withoutShape == .ended(runId: "test-run-2", outcome: .final, text: ""))
    }

    @Test("A message sent while the app was away shows once after the reconnect, and not again")
    func messageToolAfterReconnect() async throws {
        let harness = try ClientHarness()
        let page = try Frames.object("message-tool-history.json")
        let socket = try await harness.paired(history: { id in
            Frames.reply(page, id: id, keeping: { Frames.seq(of: $0) < 32 })
        })
        socket.drop()
        await harness.waitOutReconnect()
        let next = try await harness.connect(1, history: { Frames.reply(page, id: $0) })
        let haiku = try Frames.text(of: Frames.messages(of: page).first { Frames.seq(of: $0) == 36 })
        let shown = await harness.nextSessionMessage()
        #expect(shown?.withoutShape == ChatSessionMessage(
            messageId: "test-message-37",
            runId: "test-run-9",
            seq: 36,
            text: haiku,
            wasMissed: true
        ))
        next.drop()
        await harness.waitOutReconnect()
        let third = try await harness.connect(2, history: { Frames.reply(page, id: $0) })
        try await harness.expectNoMoreReplies(socket: third, count: 1)
    }

    @Test("A followed message-tool run that ended while the app was away ends with the message as its reply")
    func followedMessageToolRunAfterReconnect() async throws {
        let harness = try ClientHarness()
        let page = try Frames.object("message-tool-history.json")
        try await harness.droppedWhileFollowing(runId: "test-run-9", first: { id in
            Frames.reply(page, id: id, keeping: { Frames.seq(of: $0) < 32 })
        })
        let next = try await harness.connect(1, history: { Frames.reply(page, id: $0) })
        let haiku = try Frames.text(of: Frames.messages(of: page).first { Frames.seq(of: $0) == 36 })
        #expect(await harness.log.nextReply().withoutShape == .ended(runId: "test-run-9", outcome: .final, text: haiku))
        // The reconcile leaves the run's own messages to its reply.
        try await harness.expectNoMoreReplies(socket: next, count: 2)
    }

    // MARK: Session messages cut short

    @Test("A session.message cut short is fetched whole with chat.message.get and shown once")
    func truncatedSessionMessageFetchedWhole() async throws {
        let harness = try ClientHarness()
        let socket = try await harness.paired()
        let long = try Frames.object("message-tool-long.json")
        let event = try Frames.dictionary(long["sessionMessage"])
        socket.deliver(Frames.event(event, seq: 1))
        let get = try await socket.nextRequest()
        #expect(get.method == GatewayMethod.chatMessageGet)
        #expect(get.params["messageId"]?.string == "test-message-1")
        let whole = try Frames.dictionary(long["messageGet"])
        socket.deliver(Frames.reply(whole, id: get.id))
        let shown = await harness.nextSessionMessage()
        let text = try Frames.text(of: Frames.messageOf(whole))
        #expect(text.count == 9_626)
        #expect(shown?.withoutShape == ChatSessionMessage(
            messageId: "test-message-1",
            runId: "test-run-1",
            seq: 42,
            text: text,
            wasFetchedWhole: true
        ))
        // The same message again shows nothing.
        socket.deliver(Frames.event(event, seq: 2))
        try await harness.expectNoMoreReplies(socket: socket, count: 1)
    }

    @Test("A session.message that can't be fetched whole shows the cut copy, marked incomplete")
    func truncatedSessionMessageIncomplete() async throws {
        let harness = try ClientHarness()
        let socket = try await harness.paired()
        let long = try Frames.object("message-tool-long.json")
        let event = try Frames.dictionary(long["sessionMessage"])
        socket.deliver(Frames.event(event, seq: 1))
        let get = try await socket.nextRequest()
        socket.deliver(Frames.errorResponse(id: get.id, code: "UNAVAILABLE", message: "try later"))
        let shown = await harness.nextSessionMessage()
        let cut = try Frames.text(of: Frames.dictionary(Frames.dictionary(event["payload"])["message"]))
        #expect(cut.count == 8_018)
        #expect(shown?.text == cut)
        #expect(shown?.isIncomplete == true)
        #expect(shown?.wasFetchedWhole == false)
    }

    // MARK: Reconcile

    @Test("After a reset into a new session, its messages are new though their seq numbers are below the mark")
    func resetIntoNewSession() async throws {
        let harness = try ClientHarness()
        let page = try Frames.object("message-tool-history.json")
        let socket = try await harness.paired(history: { Frames.reply(page, id: $0) })
        // A recorded turn's session.message at seq 44 moves the mark past every seq of the next page.
        let preamble = try Frames.list(JSONSerialization.jsonObject(with: Fixtures.data("frames/preamble-run.json")))
        let turn = try #require(preamble.first { $0["event"] as? String == GatewayEventName.sessionMessage })
        #expect(try Frames.dictionary(turn["payload"])["messageSeq"] as? Int == 44)
        socket.deliver(Frames.event(turn, seq: 1))
        let reset = try Frames.object("session-reset-synthetic.json")
        socket.deliver(Frames.event(try Frames.dictionary(reset["sessionsChanged"]), seq: 2))
        let refetch = try await socket.nextRequest()
        #expect(refetch.method == GatewayMethod.chatHistory)
        let after = try Frames.dictionary(reset["historyAfter"])
        #expect(try Frames.dictionary(after["payload"])["sessionId"] as? String == "test-session-2")
        socket.deliver(Frames.reply(after, id: refetch.id))
        let expected = try Frames.messages(of: after).filter { message in
            try message["role"] as? String == "assistant" && !Frames.text(of: message).isEmpty
        }
        #expect(expected.count == 12)
        #expect(expected.allSatisfy { Frames.seq(of: $0) < 44 })
        let cut = try #require(expected.first { ($0["__openclaw"] as? [String: Any])?["truncated"] as? Bool == true })
        let cutId = try #require(Frames.messageId(of: cut))
        // The rest show at once; the cut one once chat.message.get has given it whole.
        var shown: [String?] = []
        for _ in 1..<expected.count {
            shown.append(await harness.nextSessionMessage()?.messageId)
        }
        let get = try await socket.nextRequest()
        #expect(get.method == GatewayMethod.chatMessageGet)
        #expect(get.params["messageId"]?.string == cutId)
        var whole = try Frames.object("chat-message-get.json")
        var payload = try Frames.dictionary(whole["payload"])
        var message = try Frames.dictionary(payload["message"])
        var meta = try Frames.dictionary(message["__openclaw"])
        meta["id"] = cutId
        message["__openclaw"] = meta
        payload["message"] = message
        whole["payload"] = payload
        socket.deliver(Frames.reply(whole, id: get.id))
        let last = await harness.nextSessionMessage()
        shown.append(last?.messageId)
        #expect(last?.wasFetchedWhole == true)
        #expect(last?.text.count == 9_626)
        let rest = expected.compactMap(Frames.messageId(of:)).filter { $0 != cutId }
        #expect(shown == rest + [cutId])
    }

    @Test("A refetch of the same session reports only what's newer than the mark")
    func refetchSameSession() async throws {
        let harness = try ClientHarness()
        let page = try Frames.object("message-tool-history.json")
        let socket = try await harness.paired(history: { Frames.reply(page, id: $0) })
        let reset = try Frames.object("session-reset-synthetic.json")
        socket.deliver(Frames.event(try Frames.dictionary(reset["sessionsChanged"]), seq: 1))
        let refetch = try await socket.nextRequest()
        socket.deliver(Frames.reply(page, id: refetch.id))
        try await harness.expectNoMoreReplies(socket: socket, count: 0)
    }

    @Test("sessions.changed that names a message isn't a reset, and fetches nothing")
    func sessionsChangedWithMessage() async throws {
        let harness = try ClientHarness()
        let socket = try await harness.paired()
        socket.deliver(Frames.json([
            "type": "event",
            "event": GatewayEventName.sessionsChanged,
            "seq": 1,
            "payload": ["sessionKey": Self.session, "phase": "message", "messageId": "m-1"]
        ]))
        try await harness.expectNoMoreReplies(socket: socket, count: 0)
    }

    // MARK: The subscription

    @Test("A refused subscription is reported, and history is still read")
    func subscriptionRefused() async throws {
        let harness = try ClientHarness()
        await harness.client.pair(gatewayToken: ClientHarness.gatewayToken)
        let (socket, connect) = try await harness.challenge(0)
        socket.deliver(try Frames.helloOk(id: connect.id))
        let subscribe = try await socket.nextRequest()
        #expect(subscribe.method == GatewayMethod.sessionsMessagesSubscribe)
        socket.deliver(Frames.errorResponse(id: subscribe.id, code: "INVALID_REQUEST", message: "unknown method"))
        let failed = await harness.log.next { event in
            if case .subscriptionFailed = event { true } else { false }
        }
        #expect(failed == .subscriptionFailed(code: "INVALID_REQUEST"))
        #expect(try await socket.nextRequest().method == GatewayMethod.chatHistory)
    }

    @Test("An unanswered subscription times out, is reported, and history is still read")
    func subscriptionTimeout() async throws {
        let harness = try ClientHarness()
        await harness.client.pair(gatewayToken: ClientHarness.gatewayToken)
        let (socket, connect) = try await harness.challenge(0)
        socket.deliver(try Frames.helloOk(id: connect.id))
        #expect(try await socket.nextRequest().method == GatewayMethod.sessionsMessagesSubscribe)
        // The subscription's timeout and the watchdog.
        await harness.clock.advance(by: .seconds(30), afterSleepers: 2)
        let failed = await harness.log.next { event in
            if case .subscriptionFailed = event { true } else { false }
        }
        #expect(failed == .subscriptionFailed(code: "timeout"))
        #expect(try await socket.nextRequest().method == GatewayMethod.chatHistory)
    }
}

extension ClientHarness {
    /// Pairs with `first` as the first page (which sets the reconcile mark), follows `runId` with
    /// a delta, drops the socket and waits out the reconnect.
    func droppedWhileFollowing(
        runId: String,
        first: @escaping (String) throws -> String = { Frames.history(id: $0) }
    ) async throws {
        let socket = try await paired(history: first)
        socket.deliver(Frames.chat(seq: 1, runId: runId, state: "delta", deltaText: "It", snapshot: "It"))
        #expect(await log.nextReply() == .text(runId: runId, fullText: "It"))
        socket.drop()
        await waitOutReconnect()
    }

    /// Proves that nothing more was reported: a request sent now is answered with no reply between.
    func expectNoMoreReplies(
        socket: ScriptedSocket,
        count: Int,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let client = self.client
        let pending = Task { try await client.history(limit: 1) }
        let last = try await socket.nextRequest()
        #expect(last.params["limit"]?.number == 1, sourceLocation: sourceLocation)
        socket.deliver(Frames.history(id: last.id))
        _ = try await pending.value
        #expect(log.replies.count == count, sourceLocation: sourceLocation)
    }

    /// The next reply, which must be a session message.
    func nextSessionMessage(
        sourceLocation: SourceLocation = #_sourceLocation
    ) async -> ChatSessionMessage? {
        let reply = await log.nextReply()
        guard case let .sessionMessage(message) = reply else {
            Issue.record("expected a session message, got \(reply)", sourceLocation: sourceLocation)
            return nil
        }
        return message
    }
}

extension ChatSessionMessage {
    /// The message with its shape left out, to compare with an expected one.
    var withoutShape: Self {
        ChatSessionMessage(
            messageId: messageId,
            runId: runId,
            seq: seq,
            text: text,
            isIncomplete: isIncomplete,
            wasFetchedWhole: wasFetchedWhole,
            wasMissed: wasMissed
        )
    }
}

/// Recorded frames, read and changed as little as each test needs.
extension Frames {
    static func object(_ name: String) throws -> [String: Any] {
        try dictionary(JSONSerialization.jsonObject(with: Fixtures.data("frames/\(name)")))
    }

    static func dictionary(_ value: Any?) throws -> [String: Any] {
        guard let dictionary = value as? [String: Any] else { throw ScriptError.missingFixture("an object") }
        return dictionary
    }

    static func list(_ value: Any?) throws -> [[String: Any]] {
        guard let list = value as? [[String: Any]] else { throw ScriptError.missingFixture("a list") }
        return list
    }

    /// A recorded response with its id replaced, and its page's messages filtered.
    static func reply(
        _ frame: [String: Any],
        id: String,
        keeping keep: ([String: Any]) -> Bool = { _ in true }
    ) -> String {
        var frame = frame
        frame["id"] = id
        if var payload = frame["payload"] as? [String: Any], let messages = payload["messages"] as? [[String: Any]] {
            payload["messages"] = messages.filter(keep)
            frame["payload"] = payload
        }
        return json(frame)
    }

    /// A recorded event with its seq replaced.
    static func event(_ frame: [String: Any], seq: Int) -> String {
        var frame = frame
        frame["seq"] = seq
        return json(frame)
    }

    static func messages(of page: [String: Any]) throws -> [[String: Any]] {
        try list(dictionary(page["payload"])["messages"])
    }

    /// A response's `payload.message`.
    static func messageOf(_ frame: [String: Any]) throws -> [String: Any] {
        try dictionary(dictionary(frame["payload"])["message"])
    }

    static func seq(of message: [String: Any]) -> Int {
        (message["__openclaw"] as? [String: Any])?["seq"] as? Int ?? 0
    }

    static func messageId(of message: [String: Any]) -> String? {
        (message["__openclaw"] as? [String: Any])?["id"] as? String
    }

    /// A message's text parts, joined.
    static func text(of message: [String: Any]?) throws -> String {
        let message = try dictionary(message)
        if let text = message["content"] as? String {
            return text
        }
        return (message["content"] as? [[String: Any]] ?? [])
            .filter { $0["type"] as? String == "text" }
            .compactMap { $0["text"] as? String }
            .joined()
    }

    /// The text of the session.message frame for message `id`.
    static func sessionMessageText(in frames: [[String: Any]], id: String) throws -> String {
        let frame = frames.first { frame in
            frame["event"] as? String == GatewayEventName.sessionMessage
                && (frame["payload"] as? [String: Any])?["messageId"] as? String == id
        }
        return try text(of: dictionary(dictionary(frame)["payload"])["message"] as? [String: Any])
    }

    /// A chat.history page.
    static func page(
        id: String,
        sessionId: String = "test-session-1",
        messages: [[String: Any]],
        hasMore: Bool = false,
        nextOffset: Int? = nil
    ) -> String {
        var payload: [String: Any] = [
            "sessionKey": GatewayClient.defaultSessionKey,
            "sessionId": sessionId,
            "messages": messages,
            "hasMore": hasMore
        ]
        payload["nextOffset"] = nextOffset
        return response(id: id, payload: payload)
    }

    /// Run `runId`'s turn: the user message the gateway keys `<run id>:user`.
    static func turn(runId: String, seq: Int) -> [String: Any] {
        [
            "role": "user",
            "content": "Contract test turn.",
            "__openclaw": ["id": "turn-\(seq)", "seq": seq, "idempotencyKey": "\(runId):user"]
        ]
    }

    static func message(_ text: String, runId: String, id: String, seq: Int) -> [String: Any] {
        [
            "role": "assistant",
            "content": [["type": "text", "text": text]],
            "__openclaw": ["id": id, "runId": runId, "seq": seq]
        ]
    }

    static func toolCall(runId: String, id: String, seq: Int) -> [String: Any] {
        [
            "role": "assistant",
            "content": [["type": "toolCall", "name": "exec"]],
            "__openclaw": ["id": id, "runId": runId, "seq": seq]
        ]
    }
}
