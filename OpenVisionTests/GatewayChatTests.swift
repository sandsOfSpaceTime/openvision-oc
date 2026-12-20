// OpenVision OC - GatewayChatTests.swift
// The typed chat and the voice screen's adapter against a scripted gateway (docs/fork/PLAN.md
// sections 6 and 12; decisions 85, 92 and 93): one growing reply, stop, send again, each reply to
// whoever asked, a message the agent sends with the message tool, and a run that leaves nothing.

import OVCore
import XCTest
@testable import OpenVision

@MainActor
final class GatewayChatTests: XCTestCase {
    private var rig: GatewayRig!
    private var chat: GatewayChat!
    private var questions: [String] = []
    private var answers: [String] = []

    override func setUp() async throws {
        rig = GatewayRig()
        chat = GatewayChat(gateway: rig.service, history: .init(
            addQuestion: { [weak self] in self?.questions.append($0) },
            addReply: { [weak self] in self?.answers.append($0) }
        ))
    }

    override func tearDown() async throws {
        rig.tearDown()
    }

    /// Sends `text`, has the gateway take it, and returns its run id.
    private func ask(_ text: String, on socket: ScriptedSocket) async throws -> String {
        let sending = chat.send(text)
        let request = try await socket.nextRequest()
        rig.accept(request, on: socket)
        await sending?.value
        return try XCTUnwrap(request.params["idempotencyKey"]?.string)
    }

    func testAReplyStreamsIntoOneMessage() async throws {
        let socket = try await rig.connected()
        let runId = try await ask("  What's on today? ", on: socket)
        XCTAssertTrue(chat.transcript.isWaitingForReply)

        socket.deliver(Frames.chat(seq: 1, runId: runId, state: "delta", deltaText: "You", snapshot: "You"))
        await rig.eventually("the first words") { chat.transcript.messages.last?.text == "You" }
        XCTAssertEqual(chat.transcript.messages.last?.status, .streaming)
        socket.deliver(Frames.chat(seq: 2, runId: runId, state: "final", snapshot: "You have two meetings."))
        await rig.eventually("the whole reply") { chat.transcript.messages.last?.status == .complete }
        XCTAssertEqual(chat.transcript.messages.map(\.text), ["What's on today?", "You have two meetings."])
        XCTAssertFalse(chat.transcript.isWaitingForReply)
        XCTAssertEqual(questions, ["What's on today?"])
        XCTAssertEqual(answers, ["You have two meetings."])
    }

    func testStoppingAReply() async throws {
        let socket = try await rig.connected()
        let runId = try await ask("Tell me a long story", on: socket)
        let stopping = chat.stop()
        let abort = try await socket.nextRequest()
        XCTAssertEqual(abort.method, "chat.abort")
        XCTAssertEqual(abort.params["runId"]?.string, runId)
        socket.deliver(Frames.response(id: abort.id, payload: ["ok": true, "aborted": true, "runIds": [runId]]))
        await stopping?.value
        socket.deliver(Frames.chat(seq: 1, runId: runId, state: "aborted", snapshot: "Once"))
        await rig.eventually("stopped") { chat.transcript.messages.last?.status == .stopped }
        XCTAssertFalse(chat.transcript.isWaitingForReply)
        XCTAssertNil(chat.stop(), "nothing left to stop")
    }

    func testATypedStopWordStopsInsteadOfAsking() async throws {
        let socket = try await rig.connected()
        _ = try await ask("Tell me a long story", on: socket)
        let stopping = chat.send("stop")
        let abort = try await socket.nextRequest()
        XCTAssertEqual(abort.method, "chat.abort")
        socket.deliver(Frames.response(id: abort.id, payload: ["ok": true, "aborted": true, "runIds": []]))
        await stopping?.value
        XCTAssertEqual(questions, ["Tell me a long story"], "a stop word isn't a question")
    }

    func testAQuestionDuringAReplyInterruptsIt() async throws {
        let socket = try await rig.connected()
        _ = try await ask("Tell me a long story", on: socket)
        let sending = chat.send("Never mind, what time is it?")
        let request = try await socket.nextRequest()
        XCTAssertEqual(request.params["queueMode"]?.string, ChatQueueMode.interrupt.rawValue)
        rig.accept(request, on: socket)
        await sending?.value
    }

    func testAFailedMessageIsSentAgainAsTheSameTurn() async throws {
        let socket = try await rig.connected()
        let sending = chat.send("Hello")
        let first = try await socket.nextRequest()
        socket.deliver(Frames.errorResponse(id: first.id, code: "UNAVAILABLE", message: "busy"))
        await sending?.value
        let failed = try XCTUnwrap(chat.transcript.messages.last)
        guard case .failed = failed.status else { return XCTFail("\(failed.status)") }
        XCTAssertTrue(chat.canRetry(failed))

        let again = chat.retry(failed)
        let second = try await socket.nextRequest()
        XCTAssertEqual(second.params["idempotencyKey"], first.params["idempotencyKey"])
        rig.accept(second, on: socket)
        await again?.value
        XCTAssertEqual(chat.transcript.messages.map(\.status), [.sent])
        XCTAssertFalse(chat.canRetry(failed))
        XCTAssertEqual(questions, ["Hello"], "kept once in History")
    }

    // MARK: - Messages and runs with no text

    func testAMessageToolReplyShowsOnceAndGoesToHistoryOnce() async throws {
        let socket = try await rig.connected()
        let runId = try await ask("Send me a haiku", on: socket)
        let haiku = "Grey clouds gather low"
        rig.deliverMessage(haiku, runId: runId, id: "m-1", seq: 1, messageSeq: 5, on: socket)
        socket.deliver(Frames.chat(seq: 2, runId: runId, state: "final"))
        await rig.eventually("the haiku") { chat.transcript.messages.count == 2 }
        XCTAssertEqual(chat.transcript.messages.map(\.text), ["Send me a haiku", haiku])
        XCTAssertEqual(chat.transcript.messages.map(\.status), [.complete, .complete])
        XCTAssertFalse(chat.transcript.isWaitingForReply)
        XCTAssertEqual(answers, [haiku])

        // The gateway's second final, and the same message again, change nothing.
        socket.deliver(Frames.chat(seq: 3, runId: runId, state: "final"))
        rig.deliverMessage(haiku, runId: runId, id: "m-1", seq: 4, messageSeq: 5, on: socket)
        let other = try await ask("Thanks", on: socket)
        socket.deliver(Frames.chat(seq: 5, runId: other, state: "final", snapshot: "You're welcome."))
        await rig.eventually("the next reply") { answers.count == 2 }
        XCTAssertEqual(answers, [haiku, "You're welcome."])
        XCTAssertEqual(chat.transcript.messages.map(\.text), ["Send me a haiku", haiku, "Thanks", "You're welcome."])
    }

    func testARunThatLeavesNothingSaysSoUnderTheQuestion() async throws {
        let socket = try await rig.connected()
        let runId = try await ask("Count the words", on: socket)
        socket.deliver(Frames.chat(seq: 1, runId: runId, state: "final"))
        await rig.eventually("the run ends") { !chat.transcript.isWaitingForReply }
        await rig.clock.sleeper(lasting: GatewayClient.recheckDelay)
        rig.clock.advance(by: GatewayClient.recheckDelay)
        let look = try await socket.nextRequest()
        XCTAssertEqual(look.method, "chat.history")
        socket.deliver(Frames.history(id: look.id))
        await rig.eventually("the note") { chat.transcript.messages.last?.status == .unanswered }
        XCTAssertEqual(chat.transcript.messages.map(\.text), ["Count the words"])
        XCTAssertEqual(answers, [])
    }

    func testAMessageFromAVoiceRunStaysOffTheChat() async throws {
        let socket = try await rig.connected()
        let openClaw = OpenClawService(gateway: rig.service)
        let sending = Task { try await openClaw.sendMessage("Send me a haiku") }
        let request = try await socket.nextRequest()
        let runId = try XCTUnwrap(request.params["idempotencyKey"]?.string)
        rig.accept(request, on: socket)
        try await sending.value
        rig.deliverMessage("Grey clouds gather low", runId: runId, id: "m-1", seq: 1, messageSeq: 5, on: socket)
        socket.deliver(Frames.chat(seq: 2, runId: runId, state: "final"))
        await rig.eventually("the run ends") { !openClaw.isProcessing }
        XCTAssertTrue(chat.transcript.messages.isEmpty)
        XCTAssertEqual(answers, [])
    }

    // MARK: - The voice screen

    func testVoiceRepliesGoToTheVoiceScreenOnly() async throws {
        let socket = try await rig.connected()
        let openClaw = OpenClawService(gateway: rig.service)
        XCTAssertEqual(openClaw.connectionState, .connected)
        var spoken: [String] = []
        openClaw.onAgentMessage = { spoken.append($0) }
        let sending = Task { try await openClaw.sendMessage("What time is it?") }
        let request = try await socket.nextRequest()
        let runId = try XCTUnwrap(request.params["idempotencyKey"]?.string)
        rig.accept(request, on: socket)
        try await sending.value
        XCTAssertTrue(openClaw.isProcessing)
        socket.deliver(Frames.chat(seq: 1, runId: runId, state: "final", snapshot: "Ten past nine."))
        await rig.eventually("spoken") { spoken == ["Ten past nine."] }
        XCTAssertFalse(openClaw.isProcessing)
        XCTAssertTrue(chat.transcript.messages.isEmpty)

        // And the other way round.
        let typed = try await ask("Hello", on: socket)
        socket.deliver(Frames.chat(seq: 2, runId: typed, state: "final", snapshot: "Hi."))
        await rig.eventually("typed reply") { answers == ["Hi."] }
        XCTAssertEqual(spoken, ["Ten past nine."])
    }

    func testInterruptingAVoiceRequest() async throws {
        let socket = try await rig.connected()
        let openClaw = OpenClawService(gateway: rig.service)
        var spoken: [String] = []
        openClaw.onAgentMessage = { spoken.append($0) }
        let sending = Task { try await openClaw.sendMessage("Tell me a long story") }
        let request = try await socket.nextRequest()
        let runId = try XCTUnwrap(request.params["idempotencyKey"]?.string)
        rig.accept(request, on: socket)
        try await sending.value

        let interrupting = Task { await openClaw.interrupt() }
        let abort = try await socket.nextRequest()
        XCTAssertEqual(abort.params["runId"]?.string, runId)
        XCTAssertFalse(openClaw.isProcessing)
        socket.deliver(Frames.response(id: abort.id, payload: ["ok": true, "aborted": true, "runIds": [runId]]))
        await interrupting.value
        socket.deliver(Frames.chat(seq: 1, runId: runId, state: "aborted", snapshot: "Once"))
        await rig.eventually("the run ends") { rig.replies.last?.runId == runId }
        XCTAssertEqual(spoken, [], "nothing is spoken after an interrupt")
    }

    func testAnUnpairedVoiceSessionSaysSo() async {
        let openClaw = OpenClawService(gateway: rig.service)
        do {
            try await openClaw.connect()
            XCTFail("connected without pairing")
        } catch {
            guard case AIBackendError.notConfigured = error else { return XCTFail("\(error)") }
        }
    }
}
