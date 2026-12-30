// OpenVision OC - Steps.swift
// The probe's steps (docs/fork/PLAN.md section 12, layer 3, and docs/fork/DECISIONS.md 43). Each
// checks what it proves and fails with a one-line reason.

import Foundation
import OVCore

/// The turns the probe sends: fixed placeholder text, so recorded frames hold nothing else. No
/// colon: the gateway strips a "Label: " prefix and treats a message that is then only a stop word,
/// such as "abort", as a stop command (docs/fork/DECISIONS.md 43 and 53). Only the stop-word step's
/// stops are meant as one.
private enum Prompt {
    static let chat = "Contract test chat turn."
    static let drop = "Contract test drop turn."
    static let finishedOffline = "Contract test finished-offline turn."
    static let abort = "Contract test abort turn."
    static let typed = "Contract test typed turn."
    static let stopWordFirst = "Contract test stop-word turn."
    static let stopWordSecond = "Contract test stop-word second turn."
    /// Only a stop word: chat.send takes it as a stop command.
    static let bareStop = "stop"
    /// A stop word behind a label: chat.send admits it as a turn, and reply dispatch strips the label.
    static let labelledStop = "Contract test: stop."
}

extension ProbeSession {
    /// The fake model streams its answer in about 6 s; offline this long, the run has ended.
    private static let offlineTime = Duration.seconds(10)
    /// How long the client must stay quiet after a refusal that stops it.
    private static let quietTime = Duration.seconds(10)

    func run() async throws {
        switch step {
        case .wrongToken:
            try await wrongToken()
        case .pair:
            try await pair(remote: false)
        case .pairRemote:
            try await pair(remote: true)
        case .chat:
            try await chat()
        case .drop:
            try await drop()
        case .finishedOffline:
            try await finishedOffline()
        case .abort:
            try await abort()
        case .stopWord:
            try await stopWord()
        case .typed:
            try await typed()
        case .longOffline, .messageTool, .messageToolOffline, .messageToolLong, .preamble, .reset, .brief:
            try await runCaptureStep()
        case .revoke:
            try await revoke()
        }
    }

    // MARK: Pairing

    /// A wrong shared token stops the client with gatewayTokenWrong, and nothing retries.
    private func wrongToken() async throws {
        guard let token = environment.token else { throw ProbeFailure("no token") }
        await client.pair(gatewayToken: token)
        let reason = try await waitFor("the client to stop", within: .seconds(20)) { () -> ConnectStopReason? in
            for state in events.states {
                if case let .stopped(reason) = state {
                    return reason
                }
            }
            return nil
        }
        guard reason == .gatewayTokenWrong else {
            throw ProbeFailure("stopped as \(reason.rawValue), not gatewayTokenWrong")
        }
        let codes = transport.refusals.map(\.code)
        guard codes == ["AUTH_TOKEN_MISMATCH"] else {
            throw ProbeFailure("refused with \(codes), not only AUTH_TOKEN_MISMATCH")
        }
        Output.line("refused with AUTH_TOKEN_MISMATCH; stopped as gatewayTokenWrong")
        try await Task.sleep(for: Self.quietTime)
        guard transport.attempts == 1, await client.state == .stopped(.gatewayTokenWrong) else {
            throw ProbeFailure("the client tried \(transport.attempts) sockets; expected 1 and no retry")
        }
        Output.line("no retry in \(Int(Self.quietTime / .seconds(1))) s")
    }

    /// Pairs with the shared token: polls while the request waits, keeps its id, connects once
    /// run.sh approves it, then connects afresh with only the device token. Remote, it polls past the
    /// auth lockout's 10 failures a minute, to show a pairing refusal isn't counted as one.
    private func pair(remote: Bool) async throws {
        guard let token = environment.token else { throw ProbeFailure("no token") }
        if remote, environment.isLoopback {
            throw ProbeFailure("pair-remote needs a non-loopback GATEWAY_PROBE_URL")
        }
        await client.setApprovalPolling(true)
        await client.pair(gatewayToken: token)
        let requestId = try await pairingRequest(polls: remote ? 12 : 2, within: .seconds(remote ? 75 : 30))
        try handOff("device-id", identity.deviceId)
        try handOff("request-id", requestId)

        let connection = try await connected(within: .seconds(90))
        guard connection.authMethod == "token" else {
            throw ProbeFailure("hello-ok's auth method is \(connection.authMethod ?? "missing"), not token")
        }
        guard transport.connects.last?.frame["params"]?["auth"]?.objectKeys == ["token"] else {
            throw ProbeFailure("the approved connect didn't send only auth.token")
        }
        await client.storeWritesFinished()
        guard store.hasDeviceToken else {
            throw ProbeFailure("hello-ok's device token wasn't saved")
        }
        Output.line("approved: hello-ok by token, device token saved")
        try await connectWithDeviceToken()
    }

    /// Waits for `polls` connects refused with PAIRING_REQUIRED, all for one request the client is
    /// waiting on, and returns its id.
    private func pairingRequest(polls: Int, within timeout: Duration) async throws -> String {
        let started = ContinuousClock.now
        let refusals = try await waitFor("\(polls) pairing refusals", within: timeout) {
            let refusals = transport.refusals
            let other = refusals.contains { $0.code != "PAIRING_REQUIRED" }
            return refusals.count >= polls || other ? refusals : nil
        }
        let codes = Set(refusals.map(\.code))
        guard codes == ["PAIRING_REQUIRED"] else {
            throw ProbeFailure("refused with \(codes.sorted()), not only PAIRING_REQUIRED")
        }
        guard let requestId = refusals.first?.requestId,
              refusals.allSatisfy({ $0.requestId == requestId })
        else {
            throw ProbeFailure("the connects got different pairing request ids")
        }
        guard case let .waitingForApproval(waitingFor, replaced) = await client.state,
              waitingFor == requestId, !replaced
        else {
            throw ProbeFailure("the client isn't waiting for the request")
        }
        let seconds = Int(started.duration(to: .now) / .seconds(1))
        Output.line("\(refusals.count) connects in \(seconds) s refused with PAIRING_REQUIRED and one request id")
        return requestId
    }

    /// A fresh client with the stored device token connects with only auth.deviceToken.
    private func connectWithDeviceToken() async throws {
        await renewClient()
        try await client.start()
        let fresh = try await connected()
        guard fresh.authMethod == "device-token" else {
            throw ProbeFailure("the fresh hello-ok's auth method is \(fresh.authMethod ?? "missing"), not device-token")
        }
        guard transport.connects.last?.frame["params"]?["auth"]?.objectKeys == ["deviceToken"] else {
            throw ProbeFailure("the fresh connect didn't send only auth.deviceToken")
        }
        Output.line("fresh connect: only auth.deviceToken, hello-ok by device-token")
        await client.stop()
    }

    // MARK: Chat

    /// How many of the run's texts hold streamed words. The first text can be the empty in-flight
    /// run adopted from the chat.history that follows every hello-ok.
    private func streamed(_ runId: String) -> Int {
        events.texts(runId: runId).filter { !$0.isEmpty }.count
    }

    /// One turn streams growing texts, then a final with the whole answer.
    private func chat() async throws {
        let answer = try answer()
        try await startConnected()
        let runId = try await sendTurn(Prompt.chat)
        let ending = try await ending(of: runId, within: .seconds(45))
        let texts = events.texts(runId: runId)
        let retractions = try checkTexts(texts, answer: answer)
        try checkFinal(ending, answer: answer)
        guard texts.count >= 3 else {
            throw ProbeFailure("only \(texts.count) text updates; expected a stream")
        }
        Output.line("streamed \(texts.count) texts, \(retractions) retracted; final \(ending.1.count) characters")
        await client.stop()
    }

    /// The socket drops mid-reply with no close frame; the client reconnects, adopts the run in
    /// flight and ends with the whole answer, nothing doubled.
    private func drop() async throws {
        let answer = try answer()
        try await startConnected()
        let runId = try await sendTurn(Prompt.drop)
        try await waitFor("two streamed texts", within: .seconds(30)) {
            streamed(runId) >= 2 ? true : nil
        }
        let socketsBefore = transport.attempts
        let textsBefore = events.texts(runId: runId).count
        transport.cut()
        Output.line("cut the socket after \(textsBefore) texts")
        try await connected(count: 2, within: .seconds(30))
        let ending = try await ending(of: runId, within: .seconds(45))
        let texts = events.texts(runId: runId)
        try checkTexts(texts, answer: answer)
        try checkFinal(ending, answer: answer)
        let adopted = transport.historyReplies(socketsAfter: socketsBefore).contains {
            $0["inFlightRun"]?["runId"]?.string == runId
        }
        guard adopted else {
            throw ProbeFailure("chat.history after the reconnect didn't have the run in flight")
        }
        Output.line("reconnected and adopted the run in flight; \(texts.count) texts, final \(ending.1.count) chars")
        await client.stop()
    }

    /// The socket drops and stays down until the run has ended; after the reconnect the reply
    /// comes from chat.history, matched by run id.
    private func finishedOffline() async throws {
        let answer = try answer()
        try await startConnected()
        let runId = try await sendTurn(Prompt.finishedOffline)
        try await waitFor("a streamed text", within: .seconds(30)) {
            streamed(runId) >= 1 ? true : nil
        }
        let socketsBefore = transport.attempts
        transport.setOffline(true)
        transport.cut()
        Output.line("cut the socket and went offline for \(Int(Self.offlineTime / .seconds(1))) s")
        try await Task.sleep(for: Self.offlineTime)
        transport.setOffline(false)
        await client.reconnectNow()
        try await connected(count: 2, within: .seconds(30))
        let ending = try await ending(of: runId, within: .seconds(30))
        try checkTexts(events.texts(runId: runId), answer: answer)
        try checkFinal(ending, answer: answer)
        let replies = transport.historyReplies(socketsAfter: socketsBefore)
        guard !replies.isEmpty, !replies.contains(where: { $0["inFlightRun"]?["runId"]?.string == runId }) else {
            throw ProbeFailure("the run was still in flight after the reconnect, so nothing was recovered")
        }
        Output.line("the run ended offline; its reply came from chat.history: \(ending.1.count) characters")
        await client.stop()
    }

    /// chat.abort stops the run: the result names it, and the reply ends as aborted.
    private func abort() async throws {
        let answer = try answer()
        try await startConnected()
        let runId = try await sendTurn(Prompt.abort)
        try await waitFor("a streamed text", within: .seconds(30)) {
            streamed(runId) >= 1 ? true : nil
        }
        let result: ChatAbortResult
        do {
            result = try await client.abort(runId: runId)
        } catch {
            throw ProbeFailure("chat.abort failed: \(error.probeDescription)")
        }
        guard result.isOk, result.aborted, result.runIds.contains(runId) else {
            throw ProbeFailure(
                "chat.abort answered ok \(result.isOk), aborted \(result.aborted), \(result.runIds.count) runs"
            )
        }
        let ending = try await ending(of: runId, within: .seconds(30))
        guard ending.0 == .aborted else {
            throw ProbeFailure("the reply ended as \(ending.0), not aborted")
        }
        try checkTexts(events.texts(runId: runId) + [ending.1], answer: answer)
        guard !ending.1.isEmpty, ending.1.count < answer.count else {
            throw ProbeFailure("the aborted reply has \(ending.1.count) characters; expected part of the answer")
        }
        Output.line("aborted: the reply ended as aborted with \(ending.1.count) of \(answer.count) characters")
        await client.stop()
    }

    // MARK: Revoke

    /// Connected when run.sh revokes the device: the gateway closes 4001, one reconnect is refused
    /// with AUTH_DEVICE_TOKEN_MISMATCH, the client asks to pair again, deletes its token, and stays
    /// quiet.
    private func revoke() async throws {
        try await startConnected()
        try handOff("device-id", identity.deviceId)
        try handOff("ready", "connected")
        Output.line("connected; waiting for the revoke")
        let close = try await waitFor("close 4001 from the gateway", within: .seconds(60)) {
            events.closes.first { $0.code == 4_001 }
        }
        Output.line("closed \(close.code) \(close.reason)")
        try await waitFor("the pairAgain state", within: .seconds(30)) {
            await client.state == .pairAgain ? true : nil
        }
        await client.storeWritesFinished()
        guard !store.hasDeviceToken else {
            throw ProbeFailure("the device token wasn't deleted")
        }
        let codes = transport.refusals.map(\.code)
        guard codes == ["AUTH_DEVICE_TOKEN_MISMATCH"] else {
            throw ProbeFailure("refused with \(codes), not only AUTH_DEVICE_TOKEN_MISMATCH")
        }
        let attempts = transport.attempts
        try await Task.sleep(for: Self.quietTime)
        guard transport.attempts == attempts, await client.state == .pairAgain else {
            throw ProbeFailure("the client tried again after pairAgain")
        }
        Output.line("one reconnect refused with AUTH_DEVICE_TOKEN_MISMATCH; pairAgain, token deleted, no retry")
    }
}

// MARK: - Stop words

extension ProbeSession {
    /// How long a bare stop word must bring no turn and no notice.
    private static let noTurnTime = Duration.seconds(3)

    /// A message that is only a stop word, sent during a reply, stops it (docs/fork/DECISIONS.md 53).
    /// Bare, chat.send answers with the abort result: the reply ends aborted and no turn or notice
    /// follows. Behind a "Label: " prefix, chat.send admits it as a turn that reply dispatch takes as
    /// a stop: the reply ends aborted, and the turn ends final with exactly OVCore's abort notice,
    /// which the speech splitter never speaks. If OpenClaw changes either, this step fails.
    private func stopWord() async throws {
        let answer = try answer()
        for prompt in [Prompt.bareStop, Prompt.labelledStop] where !StopCommand.isStopCommand(prompt) {
            throw ProbeFailure("OVCore doesn't take a \(prompt.count)-character stop prompt as a stop command")
        }
        try await startConnected()
        try await bareStopWord(answer: answer)
        try await labelledStopWord(answer: answer)
        await client.stop()
    }

    private func bareStopWord(answer: String) async throws {
        let runId = try await sendTurn(Prompt.stopWordFirst)
        try await waitFor("a streamed text", within: .seconds(30)) {
            streamed(runId) >= 1 ? true : nil
        }
        guard let result = try await sendMessage(Prompt.bareStop).stopResult else {
            throw ProbeFailure("chat.send took the bare stop word as a turn")
        }
        guard result.isOk, result.aborted, result.runIds.contains(runId) else {
            throw ProbeFailure(
                "the stop word answered ok \(result.isOk), aborted \(result.aborted), \(result.runIds.count) runs"
            )
        }
        let ending = try await ending(of: runId, within: .seconds(30))
        guard ending.0 == .aborted else {
            throw ProbeFailure("the reply ended as \(ending.0), not aborted")
        }
        try checkTexts(events.texts(runId: runId) + [ending.1], answer: answer)
        try await Task.sleep(for: Self.noTurnTime)
        let chat = transport.chatEvents
        let others = Set(chat.map(\.runId)).subtracting([runId])
        guard others.isEmpty else {
            throw ProbeFailure("\(others.count) other runs started after the bare stop word")
        }
        guard !chat.contains(where: \.holdsAbortNotice) else {
            throw ProbeFailure("the bare stop word brought the abort notice")
        }
        Output.line(
            "bare stop word: answered aborted with the run, which ended aborted with \(ending.1.count) of "
                + "\(answer.count) characters; no turn and no notice in \(Int(Self.noTurnTime / .seconds(1))) s"
        )
    }

    private func labelledStopWord(answer: String) async throws {
        let runId = try await sendTurn(Prompt.stopWordSecond)
        try await waitFor("a streamed text", within: .seconds(30)) {
            streamed(runId) >= 1 ? true : nil
        }
        let stopRunId = try await sendTurn(Prompt.labelledStop)
        guard stopRunId != runId else {
            throw ProbeFailure("the labelled stop word was acknowledged as the reply's own run")
        }
        let ending = try await ending(of: stopRunId, within: .seconds(30))
        guard ending.0 == .final, ending.1 == StopCommand.abortNotice else {
            throw ProbeFailure(
                "the stop turn ended as \(ending.0) with \(ending.1.count) characters, not final with the notice"
            )
        }
        // The client ignores the reply's events once the stop turn takes over: read them as received.
        let replyEnd = try await waitFor("the reply's end", within: .seconds(15)) {
            transport.chatEvents.first { $0.runId == runId && $0.isEnd }
        }
        guard case let .aborted(message) = replyEnd.kind else {
            throw ProbeFailure("the reply ended as \(replyEnd.endName), not aborted")
        }
        let partial = message?.text ?? ""
        guard partial.count < answer.count, answer.hasPrefix(partial) else {
            throw ProbeFailure("the aborted reply has \(partial.count) characters; expected part of the answer")
        }
        var splitter = SpeechSplitter()
        var spoken = events.texts(runId: stopRunId).flatMap { splitter.update($0, isFinal: false) }
        spoken += splitter.update(ending.1, isFinal: true)
        guard spoken.isEmpty else {
            throw ProbeFailure("the speech splitter would speak \(spoken.count) sentences of the stop turn")
        }
        Output.line(
            "labelled stop word: the reply ended aborted with \(partial.count) of \(answer.count) characters; "
                + "the stop turn ended final with exactly the abort notice, and the splitter speaks none of it"
        )
    }
}

private extension ChatEvent {
    var isEnd: Bool {
        switch kind {
        case .final, .aborted, .error: true
        case .status, .delta, .unknown: false
        }
    }

    /// How the run ended, for a failure message: never its text.
    var endName: String {
        switch kind {
        case .final: "final"
        case .aborted: "aborted"
        case .error: "error"
        case .status, .delta, .unknown: "not ended"
        }
    }

    /// True when the event's text, live or final, holds the gateway's abort notice.
    var holdsAbortNotice: Bool {
        let text: String? = switch kind {
        case let .delta(text, _, snapshot): snapshot?.text ?? text
        case let .final(message), let .aborted(message): message?.text
        case .status, .error, .unknown: nil
        }
        return text?.contains(StopCommand.abortNotice) == true
    }
}

// MARK: - Typed messages

extension ProbeSession {
    /// A message typed in the app's Chat, with its work context (docs/fork/DECISIONS.md 116): the gateway
    /// takes it, chat.history shows only the text that was typed, and the same turn sent again doesn't run
    /// again. A command with a work context is refused, which is why the app sends commands without one.
    /// run.sh checks in the fake model's log that the model saw the context, once.
    private func typed() async throws {
        let answer = try answer()
        try await startConnected()
        let runId = try await sendTurn(Prompt.typed, workContext: .typedChat)
        try checkFinal(try await ending(of: runId, within: .seconds(45)), answer: answer)

        let shown = try await userMessage(of: runId)
        guard shown == Prompt.typed else {
            throw ProbeFailure("chat.history shows \(shown.count) characters; \(Prompt.typed.count) were typed")
        }
        guard let turn = lastTurn else { throw ProbeFailure("no turn to send again") }
        guard let again = try? await client.send(turn).ack, again.runId == runId, again.status != "started" else {
            throw ProbeFailure("the same turn sent again wasn't recognised")
        }
        Output.line("history shows only the typed text; the same turn again: \(again.status)")

        let command = ChatTurn(
            sessionKey: GatewayClient.defaultSessionKey, message: "/status", workContext: .typedChat
        )
        if (try? await client.send(command)) != nil {
            throw ProbeFailure("a command with a work context was accepted")
        }
        Output.line("a command with a work context is refused")
        await client.stop()
    }

    /// The text of the run's own user message, as chat.history gives it.
    private func userMessage(of runId: String) async throws -> String {
        do {
            let history = try await client.history(limit: 20)
            guard let message = history.messages.last(where: { $0.isTurn(of: runId) }) else {
                throw ProbeFailure("chat.history doesn't have the typed message")
            }
            return message.text
        } catch let failure as ProbeFailure {
            throw failure
        } catch {
            throw ProbeFailure("chat.history failed")
        }
    }
}
