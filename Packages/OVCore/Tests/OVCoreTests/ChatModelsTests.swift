// OpenVision OC - ChatModelsTests.swift
// chat.send, chat.abort, chat.history and chat events on the wire (docs/fork/PLAN.md section 6),
// read from frames recorded from the contract test's gateway (docs/fork/DECISIONS.md 48), and one
// idempotency key per utterance (section 12).

import Foundation
import OVCore
import Testing

struct ChatModelsTests {
    @Test("chat.send carries a photo as section 6's attachment, with slashes unescaped")
    func chatSendWithPhoto() throws {
        // Base64 "/9j/+//Z": the photo's encoding contains both '/' and '+'.
        let photo = Data([0xFF, 0xD8, 0xFF, 0xFB, 0xFF, 0xD9])
        let params = ChatSendParams(
            sessionKey: "agent:main:glasses",
            message: "What am I looking at?",
            idempotencyKey: "test-key-1",
            attachments: [.jpeg(photo, width: 1_600, height: 1_200)],
            fastMode: .auto,
            queueMode: .interrupt
        )
        let data = try GatewayJSON.encoder().encode(params)
        #expect(try JSONValue.parse(data) == .object([
            "sessionKey": .string("agent:main:glasses"),
            "message": .string("What am I looking at?"),
            "idempotencyKey": .string("test-key-1"),
            "attachments": .array([.object([
                "type": .string("image"),
                "mimeType": .string("image/jpeg"),
                "content": .string("/9j/+//Z"),
                "width": .number(1_600),
                "height": .number(1_200)
            ])]),
            "fastMode": .string("auto"),
            "queueMode": .string("interrupt")
        ]))
        let raw = try #require(String(bytes: data, encoding: .utf8))
        #expect(raw.contains("\"/9j/+//Z\""))
    }

    @Test("chat.send leaves out the fields it doesn't use")
    func minimalChatSend() throws {
        let params = ChatSendParams(sessionKey: "agent:main:glasses", message: "Hi", idempotencyKey: "test-key-2")
        let json = try JSONValue.parse(GatewayJSON.encoder().encode(params))
        #expect(json.keys == ["sessionKey", "message", "idempotencyKey"])
    }

    @Test("A typed message carries the Chat's work context, as section 9's rules expect it")
    func typedWorkContext() throws {
        let params = ChatSendParams(
            sessionKey: "agent:main:glasses", message: "Hi", idempotencyKey: "test-key-3",
            workContext: .forTyped("Hi")
        )
        let json = try JSONValue.parse(GatewayJSON.encoder().encode(params))
        #expect(json["workContext"]?["page"] == .string("OpenVision Chat"))
        #expect(json["workContext"]?["detail"]?["display"] == .string("Markdown"))
        #expect(json["workContext"]?.keys == ["page", "detail"])
        #expect(json["message"] == .string("Hi"))
    }

    @Test(
        "The gateway refuses a work context on commands and stop words, so they carry none",
        arguments: ["/status", " /new", "!ls", "stop", "Please stop"]
    )
    func commandsCarryNoContext(_ message: String) {
        #expect(ChatWorkContext.forTyped(message) == nil)
    }

    @Test("fastMode is true, false, \"auto\" or \"ultrafast\" on the wire")
    func fastModeValues() throws {
        let encoder = GatewayJSON.encoder()
        let values: [ChatFastMode] = [.enabled, .disabled, .auto, .ultrafast]
        let json = try values.map { try JSONValue.parse(encoder.encode([$0])) }
        #expect(json == [
            .array([.bool(true)]),
            .array([.bool(false)]),
            .array([.string("auto")]),
            .array([.string("ultrafast")])
        ])
    }

    @Test("chat.send's ack and chat.abort's result decode")
    func replies() throws {
        let ack = try Fixtures.decode(ResponseFrame<ChatSendAck>.self, from: "frames/chat-send-ack.json")
        #expect(ack.payload?.runId == "test-run-1")
        #expect(ack.payload?.status == "started")
        let abort = try Fixtures.decode(ResponseFrame<ChatAbortResult>.self, from: "frames/chat-abort-result.json")
        let result = try #require(abort.payload)
        #expect(result.isOk)
        #expect(result.aborted)
        #expect(result.runIds == ["test-run-1"])
        let params = try JSONValue.parse(GatewayJSON.encoder().encode(
            ChatAbortParams(sessionKey: "agent:main:glasses", runId: "test-run-2")
        ))
        #expect(params == .object(["sessionKey": .string("agent:main:glasses"), "runId": .string("test-run-2")]))
        let sent = try Fixtures.decode(ResponseFrame<ChatSendReply>.self, from: "frames/chat-send-ack.json")
        #expect(sent.payload?.ack?.runId == "test-run-1")
        #expect(sent.payload?.stopResult == nil)
    }

    @Test("chat.send's answer to a stop word decodes as stopped; an answer of neither shape fails")
    func stopAnswer() throws {
        let decoder = GatewayJSON.decoder()
        let json = #"{"ok":true,"aborted":true,"runIds":["test-run-1"],"warning":"partial not saved"}"#
        let stopped = try decoder.decode(ChatSendReply.self, from: Data(json.utf8))
        #expect(stopped.ack == nil)
        let result = try #require(stopped.stopResult)
        #expect(result.isOk)
        #expect(result.aborted)
        #expect(result.runIds == ["test-run-1"])
        let idle = try decoder.decode(ChatSendReply.self, from: Data(#"{"ok":true,"aborted":false,"runIds":[]}"#.utf8))
        #expect(idle.stopResult?.aborted == false)
        #expect(throws: DecodingError.self) {
            try decoder.decode(ChatSendReply.self, from: Data(#"{"status":"started"}"#.utf8))
        }
    }

    @Test("chat.history gives the in-flight run, and each message's text, run and id")
    func history() throws {
        let frame = try Fixtures.decode(ResponseFrame<ChatHistoryPage>.self, from: "frames/chat-history-inflight.json")
        let page = try #require(frame.payload)
        #expect(page.sessionKey == "agent:main:glasses")
        #expect(page.inFlightRun == ChatInFlightRun(
            runId: "test-run-1",
            text: "This is the contract test's canned answer. It",
            startedAt: 1_737_264_014_116
        ))
        #expect(page.messages == [
            ChatMessage(
                role: "user",
                text: "Contract test chat turn.",
                messageId: "test-message-1",
                seq: 1,
                idempotencyKey: "test-run-2:user"
            ),
            ChatMessage(
                role: "assistant",
                text: Fixtures.cannedAnswer,
                runId: "test-run-2",
                messageId: "test-message-2",
                seq: 2
            ),
            ChatMessage(
                role: "user",
                text: "Contract test drop turn.",
                messageId: "test-message-3",
                seq: 3,
                idempotencyKey: "test-run-1:user"
            )
        ])
        #expect(page.messages[0].isTurn(of: "test-run-2"))
        #expect(page.messages[1].isReply(of: "test-run-2"))
        #expect(!page.hasMore)
        let params = try JSONValue.parse(GatewayJSON.encoder().encode(
            ChatHistoryParams(sessionKey: "agent:main:glasses", limit: 1)
        ))
        #expect(params == .object(["sessionKey": .string("agent:main:glasses"), "limit": .number(1)]))
    }

    @Test("Recorded history after a run ended offline holds its reply, found by run id")
    func historyAfterOfflineEnd() throws {
        let frame = try Fixtures.decode(ResponseFrame<ChatHistoryPage>.self, from: "frames/chat-history-finished.json")
        let page = try #require(frame.payload)
        #expect(page.inFlightRun == nil)
        let replies = page.messages.filter { $0.role == "assistant" }
        #expect(replies.map(\.runId) == ["test-run-1", "test-run-2", "test-run-3"])
        #expect(page.reply(forRun: "test-run-3") == .text(Fixtures.cannedAnswer))
        #expect(page.reply(forRun: "test-run-4") == .notFound)
    }

    @Test("History messages that can't be read are skipped, not fatal")
    func lenientHistory() throws {
        let json = """
        {
          "sessionKey": "agent:main:glasses",
          "messages": [
            42,
            null,
            "a bare string",
            {"role": "assistant", "content": [{"type": "text", "text": "one"}, "two", {"type": "tool_use"}, 7]},
            {"role": "assistant", "text": "from text"},
            {"role": "assistant", "content": [
              {"type": "output_text", "text": "out"}, {"type": "thinking", "text": "not spoken"}
            ]}
          ]
        }
        """
        let page = try GatewayJSON.decoder().decode(ChatHistoryPage.self, from: Data(json.utf8))
        #expect(page.messages == [
            ChatMessage(role: nil, text: "a bare string"),
            ChatMessage(role: "assistant", text: "one\ntwo"),
            ChatMessage(role: "assistant", text: "from text"),
            ChatMessage(role: "assistant", text: "out")
        ])
        #expect(page.inFlightRun == nil)
    }

    @Test("Recorded chat events decode by state, and an unknown state is kept, not fatal")
    func events() throws {
        let frames = try Fixtures.decode([EventFrame<ChatEvent>].self, from: "frames/chat-run.json")
        let events = frames.compactMap(\.payload)
        try #require(events.count == frames.count && events.count >= 6)
        #expect(events.allSatisfy { $0.runId == "test-run-1" && $0.sessionKey == "agent:main:glasses" })
        #expect(frames.compactMap(\.seq) == Array(1...frames.count))
        // Status events, then the first delta with the whole message so far, then appends.
        let statuses = events.prefix { $0.kind == .status }.count
        #expect(statuses >= 1)
        #expect(events[statuses].kind == .delta(
            text: "This",
            replace: false,
            snapshot: ChatMessage(role: "assistant", text: "This")
        ))
        #expect(events[statuses + 1].kind == .delta(text: " is", replace: false, snapshot: nil))
        // The gateway retracts the live text before final. The final keeps the whole reply in
        // content, but its display tail, which OpenClaw's readers show first, is explicitly empty:
        // read that way the final has no text, and the reducer takes the content, which carries on
        // from what streamed (docs/fork/DECISIONS.md 93 and 98).
        #expect(events[events.count - 2].kind == .delta(
            text: "",
            replace: true,
            snapshot: ChatMessage(role: "assistant", text: "")
        ))
        #expect(events[events.count - 1].kind == .final(ChatMessage(
            role: "assistant",
            text: "",
            contentText: Fixtures.cannedAnswer
        )))
        guard case let .final(final) = events[events.count - 1].kind else {
            Issue.record("the last event isn't a final")
            return
        }
        let shape = try #require(final?.shape)
        #expect(shape.source == ChatMessageShape.Source.displayContent)
        #expect(shape.content == ChatMessageShape.Parts.blocks([.init(type: "text", length: Fixtures.cannedAnswer.count)]))
        #expect(shape.display == ChatMessageShape.Parts.blocks([]))
        #expect(shape.description == "role assistant, text from display, content [text 164], display [], truncated no")

        let others = """
        [
          {"runId": "r", "sessionKey": "s", "seq": 1, "state": "thinking"},
          {"runId": "r", "sessionKey": "s", "seq": 2, "state": "error", "errorMessage": "Model overloaded"},
          {"runId": "r", "sessionKey": "s", "seq": 3, "state": "aborted", "message": "Half a"},
          {"runId": "r", "sessionKey": "s", "seq": 4, "state": "delta", "deltaText": "x", "message": 5}
        ]
        """
        let decoded = try GatewayJSON.decoder().decode([ChatEvent].self, from: Data(others.utf8))
        #expect(decoded.map(\.kind) == [
            .unknown(state: "thinking"),
            .error(errorMessage: "Model overloaded"),
            .aborted(ChatMessage(role: nil, text: "Half a")),
            .delta(text: "x", replace: false, snapshot: nil)
        ])
    }

    @Test("A turn keeps one idempotency key for every retry; the next utterance gets a new one")
    func idempotencyKeys() {
        let turn = ChatTurn(sessionKey: "agent:main:glasses", message: "What time is it?")
        let firstSend = turn.params
        let retryAfterLostAck = turn.params
        #expect(retryAfterLostAck == firstSend)
        #expect(!firstSend.idempotencyKey.isEmpty)
        let sameWordsAgain = ChatTurn(sessionKey: "agent:main:glasses", message: "What time is it?")
        #expect(sameWordsAgain.params.idempotencyKey != firstSend.idempotencyKey)
    }
}
