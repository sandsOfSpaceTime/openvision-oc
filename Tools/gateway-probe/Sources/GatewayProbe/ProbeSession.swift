// OpenVision OC - ProbeSession.swift
// What every probe step shares: its environment, the device store, the recording transport, and a
// GatewayClient whose events are collected for checks.

import Foundation
import OVCore
import Synchronization

/// The probe's input, all from the environment.
struct ProbeEnvironment {
    let url: URL
    /// The shared gateway token, or a wrong one for the wrong-token step. Never printed.
    let token: String?
    let stateDirectory: URL
    let framesPath: String
    /// The fake model's canned answer.
    let answer: String?
    /// The fake model's scenario texts, for the steps that need them.
    let texts: ProbeTexts?
    let isLoopback: Bool

    init(step: Step) throws {
        let environment = ProcessInfo.processInfo.environment
        guard let rawURL = environment["GATEWAY_PROBE_URL"], let url = URL(string: rawURL),
              url.scheme == "ws", let host = url.host(), url.port != nil
        else {
            throw ProbeFailure("set GATEWAY_PROBE_URL to the gateway's ws://host:port")
        }
        guard let state = environment["GATEWAY_PROBE_STATE"], !state.isEmpty else {
            throw ProbeFailure("set GATEWAY_PROBE_STATE to the probe's state directory")
        }
        guard let frames = environment["GATEWAY_PROBE_FRAMES"], !frames.isEmpty else {
            throw ProbeFailure("set GATEWAY_PROBE_FRAMES to the JSONL file for frames")
        }
        let token = environment["GATEWAY_PROBE_TOKEN"].flatMap { $0.isEmpty ? nil : $0 }
        if step.needsToken, token == nil {
            throw ProbeFailure("set GATEWAY_PROBE_TOKEN for this step")
        }
        let answer = environment["GATEWAY_PROBE_ANSWER"].flatMap { $0.isEmpty ? nil : $0 }
        if step.needsAnswer, answer == nil {
            throw ProbeFailure("set GATEWAY_PROBE_ANSWER to the fake model's answer")
        }
        let texts = try environment["GATEWAY_PROBE_TEXTS"].flatMap { $0.isEmpty ? nil : $0 }.map(ProbeTexts.init(path:))
        if step.needsTexts, texts == nil {
            throw ProbeFailure("set GATEWAY_PROBE_TEXTS to the file of the fake model's texts")
        }
        self.url = url
        self.token = token
        stateDirectory = URL(filePath: state, directoryHint: .isDirectory)
        framesPath = frames
        self.answer = answer
        self.texts = texts
        isLoopback = host == "localhost" || host == "::1" || host == "[::1]" || host.hasPrefix("127.")
    }
}

/// A client's events, collected as they come.
final class EventCollector: Sendable {
    private let events = Mutex<[GatewayClient.Event]>([])

    static func collecting(_ stream: AsyncStream<GatewayClient.Event>) -> EventCollector {
        let collector = EventCollector()
        Task {
            for await event in stream {
                collector.events.withLock { $0.append(event) }
            }
        }
        return collector
    }

    var all: [GatewayClient.Event] {
        events.withLock { $0 }
    }

    var states: [GatewayClient.State] {
        all.compactMap { event in
            if case let .state(state) = event { state } else { nil }
        }
    }

    var connections: [GatewayClient.Connection] {
        states.compactMap { state in
            if case let .connected(connection) = state { connection } else { nil }
        }
    }

    var closes: [GatewaySocketClosed] {
        all.compactMap { event in
            if case let .closed(code, reason) = event {
                GatewaySocketClosed(code: code, reason: reason)
            } else {
                nil
            }
        }
    }

    func texts(runId: String) -> [String] {
        all.compactMap { event in
            if case let .reply(.text(id, text)) = event, id == runId { text } else { nil }
        }
    }

    func ending(runId: String) -> (outcome: ChatStreamReducer.Outcome, text: String)? {
        for event in all {
            if case let .reply(.ended(id, outcome, text, _)) = event, id == runId {
                return (outcome, text)
            }
        }
        return nil
    }

    /// Where the run's reply came from, for the log: shapes and lengths, never text.
    func endingShape(runId: String) -> ChatReplyShape? {
        for event in all {
            if case let .reply(.ended(id, _, _, shape)) = event, id == runId {
                return shape
            }
        }
        return nil
    }

    var sessionMessages: [ChatSessionMessage] {
        all.compactMap { event in
            if case let .reply(.sessionMessage(message)) = event { message } else { nil }
        }
    }

    var subscriptionFailures: [String] {
        all.compactMap { event in
            if case let .subscriptionFailed(code) = event { code } else { nil }
        }
    }
}

/// One step's store, transport, recording and client.
@MainActor
final class ProbeSession {
    let step: Step
    let environment: ProbeEnvironment
    let store: ProbeStore
    let identity: DeviceIdentity
    let transport: RecordingTransport
    private(set) var client: GatewayClient
    private(set) var events: EventCollector
    /// The turns sent, each with how many client events had come before it, for `transcript()`.
    private var sentTurns: [(at: Int, turn: ChatTurn, reply: ChatSendReply)] = []
    /// The newest turn, to send it again.
    var lastTurn: ChatTurn? { sentTurns.last?.turn }

    init(step: Step) throws {
        self.step = step
        environment = try ProbeEnvironment(step: step)
        store = try ProbeStore(directory: environment.stateDirectory)
        identity = try store.identity()
        let secrets = [environment.token, store.storedTokenValue].compactMap { $0 }
        let recorder = try FrameRecorder(path: environment.framesPath, step: step.rawValue, secrets: secrets)
        transport = RecordingTransport(recorder: recorder, isLoopback: environment.isLoopback)
        (client, events) = Self.makeClient(
            environment: environment,
            identity: identity,
            store: store,
            transport: transport
        )
    }

    /// Stops the client and starts over with a new one on the same store and transport.
    func renewClient() async {
        await client.stop()
        sentTurns = []
        (client, events) = Self.makeClient(
            environment: environment,
            identity: identity,
            store: store,
            transport: transport
        )
    }

    private static func makeClient(
        environment: ProbeEnvironment,
        identity: DeviceIdentity,
        store: ProbeStore,
        transport: RecordingTransport
    ) -> (GatewayClient, EventCollector) {
        let client = GatewayClient(
            configuration: GatewayClient.Configuration(
                url: environment.url,
                appVersion: "gateway-probe",
                timeZone: "UTC"
            ),
            identity: identity,
            tokenStore: store,
            transport: transport
        )
        return (client, EventCollector.collecting(client.events))
    }

    // MARK: Waiting and checking

    /// Checks every 50 ms until `check` returns a value, for at most `timeout`.
    @discardableResult
    func waitFor<T>(_ what: String, within timeout: Duration, _ check: () async -> T?) async throws -> T {
        let deadline = ContinuousClock.now + timeout
        while true {
            if let value = await check() {
                return value
            }
            guard ContinuousClock.now < deadline else {
                throw ProbeFailure("timed out after \(Int(timeout / .seconds(1))) s waiting for \(what)")
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Waits for hello-ok number `count` from the current client.
    @discardableResult
    func connected(count: Int = 1, within timeout: Duration = .seconds(30)) async throws -> GatewayClient.Connection {
        try await waitFor("hello-ok", within: timeout) {
            let connections = events.connections
            return connections.count >= count ? connections[count - 1] : nil
        }
    }

    /// Starts the client with the stored device token and waits for hello-ok.
    @discardableResult
    func startConnected() async throws -> GatewayClient.Connection {
        guard store.hasDeviceToken else {
            throw ProbeFailure("no device token stored; run the pair step first")
        }
        try await client.start()
        return try await connected()
    }

    /// Sends one turn and returns its run id.
    func sendTurn(_ message: String, workContext: ChatWorkContext? = nil) async throws -> String {
        guard let ack = try await sendMessage(message, workContext: workContext).ack else {
            throw ProbeFailure("chat.send took the message as a stop command")
        }
        Output.line("chat.send acknowledged: \(ack.status)")
        return ack.runId
    }

    /// Sends one message and returns the gateway's answer: a turn, or a stop command's result.
    func sendMessage(_ message: String, workContext: ChatWorkContext? = nil) async throws -> ChatSendReply {
        let turn = ChatTurn(sessionKey: GatewayClient.defaultSessionKey, message: message, workContext: workContext)
        let at = events.all.count
        do {
            let reply = try await client.send(turn)
            sentTurns.append((at, turn, reply))
            return reply
        } catch {
            throw ProbeFailure("chat.send failed: \(error.probeDescription)")
        }
    }

    /// What the app's Chat would show now: the turns sent and the client's replies, in order,
    /// through the same ChatTranscript.
    func transcript() -> ChatTranscript {
        var transcript = ChatTranscript()
        var turns = sentTurns[...]
        func sendTurns(through index: Int) {
            while let next = turns.first, next.at <= index {
                turns.removeFirst()
                transcript.send(next.turn)
                if next.reply.ack == nil {
                    transcript.stopCommandDone(next.turn)
                } else {
                    transcript.accepted(next.turn)
                }
            }
        }
        for (index, event) in events.all.enumerated() {
            sendTurns(through: index)
            if case let .reply(reply) = event {
                transcript.apply(reply)
            }
        }
        sendTurns(through: Int.max)
        return transcript
    }

    /// Waits for the run to end and returns how, with its text.
    func ending(of runId: String, within timeout: Duration) async throws -> (ChatStreamReducer.Outcome, String) {
        try await waitFor("the end of the reply", within: timeout) {
            events.ending(runId: runId)
        }
    }

    func answer() throws -> String {
        guard let answer = environment.answer else {
            throw ProbeFailure("no answer to compare with")
        }
        return answer
    }

    /// Every text must be a prefix of the answer: a doubled or garbled text fails. A text may be
    /// shorter than the one before, because the gateway retracts live text with a `replace` delta
    /// (docs/fork/DECISIONS.md 46); returns how many were.
    @discardableResult
    func checkTexts(_ texts: [String], answer: String) throws -> Int {
        var previous = 0
        var retractions = 0
        for text in texts {
            guard answer.hasPrefix(text) else {
                throw ProbeFailure("a text of \(text.count) characters isn't a prefix of the answer")
            }
            if text.count < previous {
                retractions += 1
            }
            previous = text.count
        }
        return retractions
    }

    /// The run must have ended as `final` with exactly the answer.
    func checkFinal(_ ending: (ChatStreamReducer.Outcome, String), answer: String) throws {
        guard ending.0 == .final else {
            throw ProbeFailure("the reply ended as \(ending.0), not final")
        }
        guard ending.1 == answer else {
            throw ProbeFailure("the final text has \(ending.1.count) characters; the answer has \(answer.count)")
        }
    }

    /// Writes a file for run.sh into the state directory.
    func handOff(_ name: String, _ text: String) throws {
        try store.write(name, text)
    }
}

extension Error {
    /// A short description that never includes a URL or a token.
    var probeDescription: String {
        if let error = self as? GatewayClientError {
            switch error {
            case let .requestFailed(code, _):
                return "\(error.spokenMessage) (\(code))"
            default:
                return error.spokenMessage
            }
        }
        if let closed = self as? GatewaySocketClosed {
            return "socket closed \(closed.code) \(closed.reason)"
        }
        return String(describing: type(of: self))
    }
}
