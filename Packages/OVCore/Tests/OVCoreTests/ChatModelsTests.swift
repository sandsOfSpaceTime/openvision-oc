// OpenVision OC - ChatModelsTests.swift
// chat.send, chat.abort, chat.history and chat events on the wire (docs/fork/PLAN.md section 6),
// and one idempotency key per utterance (section 12).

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
        #expect(ack.payload?.runId == "test-run-2")
        #expect(ack.payload?.status == "started")
        let abort = try Fixtures.decode(ResponseFrame<ChatAbortResult>.self, from: "frames/chat-abort-result.json")
        let result = try #require(abort.payload)
        #expect(result.isOk)
        #expect(result.aborted)
        #expect(result.runIds == ["test-run-2"])
        let params = try JSONValue.parse(GatewayJSON.encoder().encode(
            ChatAbortParams(sessionKey: "agent:main:glasses", runId: "test-run-2")
        ))
        #expect(params == .object(["sessionKey": .string("agent:main:glasses"), "runId": .string("test-run-2")]))
    }

    @Test("chat.history gives the in-flight run and the messages' text")
    func history() throws {
        let frame = try Fixtures.decode(ResponseFrame<ChatHistoryPage>.self, from: "frames/chat-history-inflight.json")
        let page = try #require(frame.payload)
        #expect(page.sessionKey == "agent:main:glasses")
        #expect(page.inFlightRun == ChatInFlightRun(
            runId: "test-run-2",
            text: "Your first meeting is at",
            startedAt: 1_737_264_001_000
        ))
        #expect(page.messages == [
            ChatMessage(role: "user", text: "What's on today?"),
            ChatMessage(role: "assistant", text: "Two meetings.")
        ])
        let params = try JSONValue.parse(GatewayJSON.encoder().encode(
            ChatHistoryParams(sessionKey: "agent:main:glasses", limit: 1)
        ))
        #expect(params == .object(["sessionKey": .string("agent:main:glasses"), "limit": .number(1)]))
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

    @Test("Chat events decode by state, and an unknown state is kept, not fatal")
    func events() throws {
        let frames = try Fixtures.decode([EventFrame<ChatEvent>].self, from: "frames/chat-run.json")
        let events = frames.compactMap(\.payload)
        try #require(events.count == 8)
        #expect(events[0].kind == .status)
        #expect(events[1].kind == .delta(
            text: "It is",
            replace: false,
            snapshot: ChatMessage(role: "assistant", text: "It is")
        ))
        #expect(events[2].kind == .delta(text: " 9.30 in", replace: false, snapshot: nil))
        #expect(events[3].sessionKey == "agent:main:desk")
        #expect(events[5].kind == .delta(text: "It is 9.30 in Chennai.", replace: true, snapshot: nil))
        #expect(events[6].kind == .final(ChatMessage(role: "assistant", text: "It is 9.30 in Chennai.")))
        #expect(events[6].seq == 5)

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
