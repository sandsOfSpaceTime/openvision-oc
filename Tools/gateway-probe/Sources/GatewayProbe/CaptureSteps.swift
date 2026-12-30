// OpenVision OC - CaptureSteps.swift
// The steps session 2.4 added (docs/fork/PLAN.md section 12, layer 3; docs/fork/DECISIONS.md 96):
// a reply longer than chat.history keeps, finished while the probe is away; replies the agent sends
// with the message tool, live, while away and long; and a turn with text before its tool calls.
// Each checks what the gateway sends, and prints the facts the app's reader relies on: shapes and
// lengths only, never text or ids. Then it checks the client: what the app's Chat would show,
// replayed through ChatTranscript, holds each reply once, whole, with no "reply unavailable".

import Foundation
import OVCore

/// The fake model's scenario texts: `node fake-model.mjs --texts`.
struct ProbeTexts: Decodable, Sendable {
    let answer: String
    let longAnswer: String
    let message: String
    let longMessage: String
    let followup: String
    let preamble: String
    let brief: String

    init(path: String) throws {
        guard let data = FileManager.default.contents(atPath: path),
              let texts = try? JSONDecoder().decode(Self.self, from: data)
        else {
            throw ProbeFailure("can't read the fake model's texts")
        }
        self = texts
    }
}

/// The prompts that pick the fake model's scenarios. No colon (see Steps.swift).
private enum CapturePrompt {
    static let long = "Contract test long turn."
    static let messageTool = "Contract test message-tool turn."
    static let messageToolOffline = "Contract test message-tool offline turn."
    static let messageToolFollowup = "Contract test message-tool followup turn."
    static let messageToolLong = "Contract test message-tool long turn."
    static let preamble = "Contract test preamble turn."
}

/// How the gateway's readers take a message's text, read from the raw frame.
private extension JSON {
    var role: String? {
        self["role"]?.string
    }

    var metadata: JSON? {
        self["__openclaw"]
    }

    var isTruncated: Bool {
        metadata?["truncated"]?.bool == true
    }

    /// `content` as a string, or its text parts joined with a newline.
    var contentText: String {
        if let text = self["content"]?.string {
            return text
        }
        let parts = self["content"]?.array ?? []
        return parts.compactMap { part -> String? in
            if let text = part.string {
                return text
            }
            let type = part["type"]?.string
            guard type == nil || type == "text" || type == "output_text" || type == "input_text" else {
                return nil
            }
            return part["text"]?.string
        }.joined(separator: "\n")
    }

    /// The shape of `content` or `openclawDisplayContent`: "missing", "string 71", or each block's
    /// type and text length. Types are the gateway's own identifiers.
    static func shape(of value: JSON?) -> String {
        guard let value else { return "missing" }
        if let text = value.string {
            return "string \(text.count)"
        }
        guard let blocks = value.array else { return "other" }
        let described = blocks.map { block -> String in
            let type = block["type"]?.string ?? "untyped"
            let length = block["text"]?.string?.count ?? block["thinking"]?.string?.count ?? 0
            return "\(type) \(length)"
        }
        return "[" + described.joined(separator: ", ") + "]"
    }

    /// A message's shape for the log: its role, content, display content and `text` field.
    var messageShape: String {
        let text = self["text"]?.string.map { "string \($0.count)" } ?? "missing"
        return "role \(role ?? "none"), content \(Self.shape(of: self["content"])), "
            + "display \(Self.shape(of: self["openclawDisplayContent"])), text \(text), "
            + "truncated \(isTruncated ? "yes" : "no")"
    }
}

extension ProbeSession {
    /// The fake model streams the long answer in about 6 s; offline this long, the run has ended.
    private static let longOfflineTime = Duration.seconds(14)
    /// How long to wait after a run's end for session messages written after it.
    private static let settleTime = Duration.seconds(3)

    func runCaptureStep() async throws {
        switch step {
        case .longOffline:
            try await longOffline()
        case .messageTool:
            try await messageTool()
        case .messageToolOffline:
            try await messageToolOffline()
        case .messageToolLong:
            try await messageToolLong()
        case .preamble:
            try await preamble()
        case .reset:
            try await reset()
        case .brief:
            try await brief()
        default:
            throw ProbeFailure("not a capture step")
        }
    }

    private func texts() throws -> ProbeTexts {
        guard let texts = environment.texts else { throw ProbeFailure("no scenario texts") }
        return texts
    }

    /// Waits for the gateway's answer to the subscription the client sends after hello-ok on a
    /// socket opened after `socket`.
    private func subscribed(socketsAfter socket: Int = 0) async throws {
        let reply = try await waitFor("the client's subscription", within: .seconds(15)) {
            transport.responses(GatewayMethod.sessionsMessagesSubscribe, socketsAfter: socket).first
        }
        guard reply["ok"]?.bool == true else {
            let code = reply["error"]?["code"]?.string ?? "no code"
            throw ProbeFailure("the gateway refused the client's sessions.messages.subscribe: \(code)")
        }
        Output.line("the client subscribed to the session's messages")
    }

    // MARK: The client

    /// What Chat would show must hold `text` as an agent message exactly `times` times, and no
    /// failure: a reply shown twice, cut short or lost fails the step.
    private func checkShown(_ text: String, times: Int = 1, label: String) throws {
        let messages = transcript().messages
        for message in messages where message.role == .agent {
            if case let .failed(reason) = message.status {
                throw ProbeFailure("\(label): Chat would show a failure: \(reason)")
            }
            if message.status == .incomplete {
                throw ProbeFailure("\(label): Chat would show a message of \(message.text.count) characters as incomplete")
            }
        }
        let shown = messages.filter { $0.role == .agent && $0.text == text }.count
        let agent = messages.filter { $0.role == .agent }.map(\.text.count)
        guard shown == times else {
            throw ProbeFailure(
                "\(label): Chat would show the \(text.count)-character message \(shown) times, not \(times); "
                    + "its agent messages have \(agent.map(String.init).joined(separator: ", ")) characters"
            )
        }
        Output.line("\(label): Chat would show the \(text.count)-character message \(times == 1 ? "once" : "\(times) times")")
    }

    /// The run's question must not carry the unanswered note: the run left a message.
    private func checkAnswered(_ runId: String, label: String) throws {
        let unanswered = events.all.contains { event in
            if case let .reply(.unanswered(id)) = event { id == runId } else { false }
        }
        guard !unanswered else {
            throw ProbeFailure("\(label): the client said the run ended without a reply")
        }
    }

    /// The run's raw `chat` payloads, in order.
    private func chatPayloads(_ runId: String) -> [JSON] {
        transport.eventPayloads(GatewayEventName.chat).filter { $0["runId"]?.string == runId }
    }

    /// Waits for the run's `final`, `aborted` or `error` and returns its raw payload.
    private func rawEnd(of runId: String, within timeout: Duration) async throws -> JSON {
        try await waitFor("the run's end", within: timeout) {
            chatPayloads(runId).first { ["final", "aborted", "error"].contains($0["state"]?.string ?? "") }
        }
    }

    /// The assistant messages that arrived as `session.message`, with their payloads.
    private func assistantSessionMessages() -> [JSON] {
        transport.eventPayloads(GatewayEventName.sessionMessage).filter { $0["message"]?.role == "assistant" }
    }

    /// Fetches one message whole with chat.message.get and returns its text.
    private func fetchWhole(_ messageId: String) async throws -> String {
        let result: ChatMessageGetResult
        do {
            result = try await client.message(id: messageId)
        } catch {
            throw ProbeFailure("chat.message.get failed: \(error.probeDescription)")
        }
        guard result.isOk, let message = result.message else {
            throw ProbeFailure("chat.message.get answered unavailable: \(result.unavailableReason ?? "no reason")")
        }
        guard !message.isTruncated else {
            throw ProbeFailure("chat.message.get returned the message still truncated")
        }
        return message.text
    }

    /// Prints how the run ended and what its final message carried.
    private func describeEnd(_ end: JSON, label: String) {
        let state = end["state"]?.string ?? "unknown"
        let message = end["message"]
        Output.line("\(label): the run ended \(state); final message \(message?.messageShape ?? "missing")")
    }

    /// Prints whether the run's live stream ever carried `text`.
    private func describeStream(_ runId: String, carrying text: String, label: String) {
        let carried = chatPayloads(runId).contains { payload in
            payload["message"]?.contentText.contains(text) == true
                || payload["deltaText"]?.string?.contains(text) == true
        }
        Output.line("\(label): the run's chat events \(carried ? "carried" : "never carried") the message")
    }

    // MARK: A cron job's message

    /// run.sh adds the cron job that docs/fork/openclaw/glasses-voice describes, and runs it. Its
    /// message must reach the app as an assistant session.message that names a run the app didn't
    /// start, because that is how Pocket mode knows a message you didn't ask for (decision 136).
    private func brief() async throws {
        let texts = try texts()
        try await startConnected()
        try await subscribed()
        try handOff("ready-brief", "connected")
        Output.line("connected; waiting for the cron job's message")
        let payload = try await waitFor("the cron job's message", within: .seconds(75)) {
            assistantSessionMessages().first
        }
        try await Task.sleep(for: Self.settleTime)
        guard let message = payload["message"] else { throw ProbeFailure("session.message without a message") }
        let run = payload["runId"]?.string ?? message.metadata?["runId"]?.string
        let kind = run.map { $0.hasPrefix("cron:") ? "a cron run" : "another run" } ?? "no run"
        Output.line("brief: \(message.messageShape), names \(kind)")
        Output.line("brief: \(assistantSessionMessages().count) assistant messages came")
        let events = transport.eventPayloads(GatewayEventName.chat)
        let states = events.compactMap { $0["state"]?.string }
        Output.line("brief: \(events.count) chat events came: \(states.isEmpty ? "none" : states.joined(separator: ", "))")
        guard message.contentText == texts.brief else {
            throw ProbeFailure("the message has \(message.contentText.count) characters; the brief has \(texts.brief.count)")
        }
        guard run != nil else { throw ProbeFailure("the message names no run") }
        let reported = self.events.sessionMessages.filter { $0.text == texts.brief }
        guard reported.count == 1, reported[0].runId == run else {
            throw ProbeFailure("the client reported the message \(reported.count) times")
        }
        try checkShown(texts.brief, label: "brief")
        await client.stop()
    }

    // MARK: Long reply, finished offline

    /// The run ends while the probe is offline. chat.history then holds the reply cut short and
    /// marked truncated, and chat.message.get returns all of it.
    private func longOffline() async throws {
        let texts = try texts()
        try await startConnected()
        let runId = try await sendTurn(CapturePrompt.long)
        try await waitFor("a streamed text", within: .seconds(30)) {
            events.texts(runId: runId).contains { !$0.isEmpty } ? true : nil
        }
        let socketsBefore = transport.attempts
        transport.setOffline(true)
        transport.cut()
        Output.line("cut the socket and went offline for \(Int(Self.longOfflineTime / .seconds(1))) s")
        try await Task.sleep(for: Self.longOfflineTime)
        transport.setOffline(false)
        await client.reconnectNow()
        try await connected(count: 2, within: .seconds(30))
        let message = try await waitFor("the reply in chat.history", within: .seconds(20)) { () -> JSON? in
            for page in transport.historyReplies(socketsAfter: socketsBefore) {
                let found = page["messages"]?.array?.last {
                    $0.role == "assistant" && $0.metadata?["runId"]?.string == runId
                }
                if let found {
                    return found
                }
            }
            return nil
        }
        Output.line("chat.history's reply: \(message.messageShape)")
        guard message.isTruncated, message.contentText.count < texts.longAnswer.count else {
            throw ProbeFailure("chat.history didn't cut the \(texts.longAnswer.count)-character reply")
        }
        guard let messageId = message.metadata?["id"]?.string else {
            throw ProbeFailure("chat.history's reply has no __openclaw.id")
        }
        let whole = try await fetchWhole(messageId)
        guard whole == texts.longAnswer else {
            throw ProbeFailure("chat.message.get returned \(whole.count) characters; the reply has \(texts.longAnswer.count)")
        }
        Output.line("chat.history cut the reply to \(message.contentText.count) characters; chat.message.get returned all \(whole.count)")
        let ending = try await ending(of: runId, within: .seconds(30))
        try checkFinal(ending, answer: texts.longAnswer)
        let shape = events.endingShape(runId: runId)
        guard case let .history(_, fetchedWhole) = shape?.source, fetchedWhole > 0 else {
            throw ProbeFailure("the client ended the run without fetching it whole: \(shape?.description ?? "no shape")")
        }
        Output.line("the client ended the run with all \(ending.1.count) characters: \(shape?.description ?? "")")
        try checkShown(texts.longAnswer, label: "long reply")
        await client.stop()
    }

    // MARK: Message tool

    /// The agent counts words with exec, sends a haiku with the message tool and ends with no text,
    /// then the same ending with a short text. The haiku arrives as an assistant session.message,
    /// and chat.history lists it under the same id and seq.
    private func messageTool() async throws {
        let texts = try texts()
        try await startConnected()
        try await subscribed()
        for (index, (prompt, label)) in [
            (CapturePrompt.messageTool, "silent"),
            (CapturePrompt.messageToolFollowup, "followup")
        ].enumerated() {
            let seen = assistantSessionMessages().count
            let runId = try await sendTurn(prompt)
            let end = try await rawEnd(of: runId, within: .seconds(60))
            try await Task.sleep(for: Self.settleTime)
            describeEnd(end, label: label)
            describeStream(runId, carrying: texts.message, label: label)
            let arrived = Array(assistantSessionMessages().dropFirst(seen))
            for payload in arrived {
                let tag = payload["runId"]?.string == runId ? "of the run" : payload["runId"] == nil ? "none" : "another"
                Output.line("\(label): session.message, run id \(tag), \(payload["message"]?.messageShape ?? "no message")")
            }
            guard let delivered = arrived.first(where: { $0["message"]?.contentText.contains(texts.message) == true }) else {
                throw ProbeFailure("\(label): no assistant session.message carried the haiku; \(arrived.count) arrived")
            }
            try await checkReconcileFields(delivered, label: label)
            if label == "followup" {
                let followed = arrived.contains { $0["message"]?.contentText.contains(texts.followup) == true }
                Output.line("followup: the short second message \(followed ? "arrived" : "never arrived") as a session.message")
            }
            // The client looks at history 2 s after an end with no text; the settle time covers it.
            try checkAnswered(runId, label: label)
            try checkShown(texts.message, times: index + 1, label: label)
            if label == "followup" {
                try checkShown(texts.followup, label: label)
            }
        }
        await client.stop()
    }

    /// The session.message's `messageId` and `messageSeq` against the same message in chat.history.
    private func checkReconcileFields(_ payload: JSON, label: String) async throws {
        do {
            _ = try await client.history(limit: 20)
        } catch {
            throw ProbeFailure("chat.history failed: \(error.probeDescription)")
        }
        guard let page = transport.lastResponse(GatewayMethod.chatHistory)?["payload"],
              let messageId = payload["messageId"]?.string
        else {
            throw ProbeFailure("\(label): no chat.history page, or the session.message has no messageId")
        }
        guard let listed = page["messages"]?.array?.first(where: { $0.metadata?["id"]?.string == messageId }) else {
            throw ProbeFailure("\(label): chat.history doesn't list the session.message's messageId")
        }
        let seq = payload["messageSeq"]?.number
        let historySeq = listed.metadata?["seq"]?.number
        let sameSession = payload["sessionId"]?.string == nil || payload["sessionId"]?.string == page["sessionId"]?.string
        Output.line(
            "\(label): chat.history lists it under the same id; messageSeq \(seq.map { "\(Int($0))" } ?? "missing"), "
                + "__openclaw.seq \(historySeq.map { "\(Int($0))" } ?? "missing"), "
                + "page sessionId \(page["sessionId"]?.string == nil ? "missing" : "present")"
                + (sameSession ? "" : ", session.message's sessionId differs")
        )
    }

    /// The haiku is sent while the probe is away (exec sleeps 4 s first). After the reconnect,
    /// chat.history holds it, with the id and seq a reconcile reads.
    private func messageToolOffline() async throws {
        let texts = try texts()
        try await startConnected()
        try await subscribed()
        let runId = try await sendTurn(CapturePrompt.messageToolOffline)
        let socketsBefore = transport.attempts
        transport.setOffline(true)
        transport.cut()
        Output.line("cut the socket and went offline for 15 s")
        try await Task.sleep(for: .seconds(15))
        transport.setOffline(false)
        await client.reconnectNow()
        try await connected(count: 2, within: .seconds(30))
        try await subscribed(socketsAfter: socketsBefore)
        let message: JSON
        do {
            message = try await waitFor("the haiku in chat.history", within: .seconds(20)) { () -> JSON? in
                for page in transport.historyReplies(socketsAfter: socketsBefore) {
                    if let found = page["messages"]?.array?.last(where: {
                        $0.role == "assistant" && $0.contentText.contains(texts.message)
                    }) {
                        return found
                    }
                }
                return nil
            }
        } catch {
            let latest = transport.historyReplies(socketsAfter: socketsBefore).last?["messages"]?.array ?? []
            for listed in latest.suffix(6) {
                Output.line("chat.history after the reconnect: \(listed.messageShape)")
            }
            throw error
        }
        let runTag = message.metadata?["runId"]?.string == runId ? "of the run" : "not the run's"
        Output.line(
            "chat.history after the reconnect lists the haiku: run id \(runTag), "
                + "id \(message.metadata?["id"] == nil ? "missing" : "present"), "
                + "seq \(message.metadata?["seq"]?.number.map { "\(Int($0))" } ?? "missing"); \(message.messageShape)"
        )
        let ending = try await ending(of: runId, within: .seconds(20))
        guard ending.0 == .final else {
            throw ProbeFailure("the client ended the run as \(ending.0), not final")
        }
        Output.line("the client ended the run: \(events.endingShape(runId: runId)?.description ?? "no shape")")
        try await Task.sleep(for: Self.settleTime)
        try checkAnswered(runId, label: "offline")
        try checkShown(texts.message, label: "offline")
        await client.stop()
    }

    /// The message tool sends about 9,500 characters: the session.message is cut short and marked
    /// truncated, and chat.message.get returns all of it.
    private func messageToolLong() async throws {
        let texts = try texts()
        try await startConnected()
        try await subscribed()
        let seen = assistantSessionMessages().count
        let runId = try await sendTurn(CapturePrompt.messageToolLong)
        let end = try await rawEnd(of: runId, within: .seconds(60))
        try await Task.sleep(for: Self.settleTime)
        describeEnd(end, label: "long message")
        let arrived = Array(assistantSessionMessages().dropFirst(seen))
        let prefix = String(texts.longMessage.prefix(200))
        guard let delivered = arrived.first(where: { $0["message"]?.contentText.hasPrefix(prefix) == true }),
              let message = delivered["message"]
        else {
            throw ProbeFailure("no assistant session.message carried the long message; \(arrived.count) arrived")
        }
        Output.line("long message: session.message \(message.messageShape)")
        guard message.isTruncated, message.contentText.count < texts.longMessage.count else {
            throw ProbeFailure("the session.message wasn't cut: \(message.contentText.count) characters")
        }
        guard let messageId = delivered["messageId"]?.string ?? message.metadata?["id"]?.string else {
            throw ProbeFailure("the long session.message has no message id")
        }
        let whole = try await fetchWhole(messageId)
        guard whole == texts.longMessage else {
            throw ProbeFailure("chat.message.get returned \(whole.count) characters; the message has \(texts.longMessage.count)")
        }
        Output.line("session.message cut the message to \(message.contentText.count) characters; chat.message.get returned all \(whole.count)")
        let reported = try await waitFor("the client's whole message", within: .seconds(15)) {
            events.sessionMessages.first { $0.text == texts.longMessage }
        }
        guard reported.wasFetchedWhole else {
            throw ProbeFailure("the client reported the long message without fetching it whole")
        }
        try checkAnswered(runId, label: "long message")
        try checkShown(texts.longMessage, label: "long message")
        await client.stop()
    }

    // MARK: A new session

    /// `/new` while subscribed: reports whether `sessions.changed` came with no `messageId` (a
    /// history reset) and whether chat.history's `sessionId` changed and its seq numbers started
    /// again. Information, not a failure (docs/fork/DECISIONS.md 92).
    private func reset() async throws {
        try await startConnected()
        try await subscribed()
        let before = try await historyPayload()
        let reply = try await sendMessage("/new")
        Output.line("/new: chat.send answered \(reply.ack == nil ? "as a stop command" : "with a turn")")
        try await Task.sleep(for: .seconds(6))
        for payload in transport.eventPayloads(GatewayEventName.sessionsChanged) {
            Output.line(
                "sessions.changed: phase \(payload["phase"]?.string ?? "missing"), "
                    + "messageId \(payload["messageId"] == nil ? "missing" : "present")"
            )
        }
        let after = try await historyPayload()
        let sameSession = before["sessionId"]?.string == after["sessionId"]?.string
        Output.line(
            "chat.history's sessionId \(sameSession ? "stayed the same" : "changed"); "
                + "newest seq \(Self.newestSeq(before)) before, \(Self.newestSeq(after)) after"
        )
        await client.stop()
    }

    /// Reads chat.history and returns its raw payload.
    private func historyPayload() async throws -> JSON {
        do {
            _ = try await client.history(limit: 20)
        } catch {
            throw ProbeFailure("chat.history failed: \(error.probeDescription)")
        }
        guard let payload = transport.lastResponse(GatewayMethod.chatHistory)?["payload"] else {
            throw ProbeFailure("no chat.history payload")
        }
        return payload
    }

    private static func newestSeq(_ page: JSON) -> String {
        let seqs = (page["messages"]?.array ?? []).compactMap { $0.metadata?["seq"]?.number }
        return seqs.max().map { "\(Int($0))" } ?? "none"
    }

    // MARK: Text before tool calls

    /// A line of text before the exec call, then the message tool, then no text. Reports whether
    /// the gateway ends the run with a final whose content is empty and that carries
    /// openclawDisplayContent; that is information, not a failure (docs/fork/DECISIONS.md 93).
    private func preamble() async throws {
        let texts = try texts()
        try await startConnected()
        try await subscribed()
        let seen = assistantSessionMessages().count
        let runId = try await sendTurn(CapturePrompt.preamble)
        let end = try await rawEnd(of: runId, within: .seconds(60))
        try await Task.sleep(for: Self.settleTime)
        describeEnd(end, label: "preamble")
        let streamed = events.texts(runId: runId).map(\.count)
        Output.line("preamble: the client saw texts of \(streamed.map(String.init).joined(separator: ", ")) characters")
        describeStream(runId, carrying: texts.preamble, label: "preamble line")
        for payload in assistantSessionMessages().dropFirst(seen) {
            Output.line("preamble: session.message \(payload["message"]?.messageShape ?? "no message")")
        }
        let message = end["message"]
        let emptyContent = message.map { $0.contentText.isEmpty } ?? false
        let hasDisplay = message?["openclawDisplayContent"]?.array != nil
        Output.line(
            emptyContent && hasDisplay
                ? "INFO preamble: recorded a final with empty content and openclawDisplayContent"
                : "INFO preamble: no final with empty content and openclawDisplayContent; the reducer test uses a synthetic frame"
        )
        // Whatever the final carried, the line that streamed stays, once, and so does the haiku.
        guard let ending = events.ending(runId: runId), ending.outcome == .final else {
            throw ProbeFailure("the client didn't end the run as final")
        }
        guard ending.text == texts.preamble else {
            throw ProbeFailure("the client ended the run with \(ending.text.count) characters, not the \(texts.preamble.count) that streamed")
        }
        Output.line("the client kept the \(ending.text.count) characters that streamed")
        try checkAnswered(runId, label: "preamble")
        try checkShown(texts.preamble, label: "preamble")
        try checkShown(texts.message, label: "preamble")
        await client.stop()
    }
}
