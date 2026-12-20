// OpenVision OC - RecordingTransport.swift
// The probe's transport (docs/fork/PLAN.md section 12, layer 3): swift-nio sockets whose every
// frame in and out is appended to a JSONL file with its secrets redacted, and kept for the probe's
// checks. A step can cut the live socket with no close frame, as a network drop would, or keep new
// sockets from opening, as a phone without a network would. The file never holds the gateway's
// URL, only whether it was loopback; make-frames.mjs refuses any recording that wasn't.

import Foundation
import OVCore
import Synchronization

/// One frame the probe sent or received, parsed and redacted.
struct RecordedFrame: Sendable {
    enum Direction: String, Sendable {
        case sent = "out"
        case received = "in"
    }

    let socket: Int
    let direction: Direction
    let frame: JSON

    var type: String? {
        frame["type"]?.string
    }

    var method: String? {
        frame["method"]?.string
    }

    var id: String? {
        frame["id"]?.string
    }
}

/// A refused `connect`: the gateway's detail code and pairing request id.
struct ConnectRefusal: Sendable, Equatable {
    let socket: Int
    let code: String
    let requestId: String?
}

/// Appends one JSON line per socket event and frame to the frames file.
final class FrameRecorder: Sendable {
    private struct State {
        var file: FileHandle
        var secrets: [String]
    }

    private let state: Mutex<State>
    private let step: String
    private let start = ContinuousClock.now

    /// `secrets` are scrubbed wherever they appear, on top of every token-named field.
    init(path: String, step: String, secrets: [String]) throws {
        let manager = FileManager.default
        if !manager.fileExists(atPath: path),
           !manager.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600]) {
            throw ProbeFailure("can't create the frames file")
        }
        guard let file = FileHandle(forWritingAtPath: path) else {
            throw ProbeFailure("can't open the frames file")
        }
        _ = try? file.seekToEnd()
        state = Mutex(State(file: file, secrets: secrets.filter { !$0.isEmpty }))
        self.step = step
    }

    /// Scrubs `secret` from everything written or kept from now on.
    func addSecret(_ secret: String) {
        guard !secret.isEmpty else { return }
        state.withLock { state in
            if !state.secrets.contains(secret) {
                state.secrets.append(secret)
            }
        }
    }

    func redact(_ json: JSON) -> JSON {
        let secrets = state.withLock { $0.secrets }
        return json.redacted(secrets: secrets)
    }

    func write(socket: Int, event: String, frame: JSON? = nil, fields: [String: JSON] = [:]) {
        var line = fields
        line["step"] = .string(step)
        line["socket"] = .number(Double(socket))
        line["event"] = .string(event)
        line["ms"] = .number((start.duration(to: .now) / .milliseconds(1)).rounded())
        if let frame {
            line["frame"] = frame
        }
        state.withLock { state in
            let text = JSON.object(line).redacted(secrets: state.secrets).text + "\n"
            try? state.file.write(contentsOf: Data(text.utf8))
        }
    }
}

/// Opens recorded swift-nio sockets.
final class RecordingTransport: GatewayTransport, Sendable {
    private struct State {
        var offline = false
        var attempts = 0
        var current: (index: Int, socket: NIOGatewaySocket)?
        var frames: [RecordedFrame] = []
    }

    let recorder: FrameRecorder
    private let base = NIOGatewayTransport()
    private let isLoopback: Bool
    private let state = Mutex(State())

    init(recorder: FrameRecorder, isLoopback: Bool) {
        self.recorder = recorder
        self.isLoopback = isLoopback
    }

    /// Every socket the client tried to open, offline ones included.
    var attempts: Int {
        state.withLock { $0.attempts }
    }

    var frames: [RecordedFrame] {
        state.withLock { $0.frames }
    }

    func open(_ url: URL) async throws -> any GatewaySocket {
        let (index, offline) = state.withLock { state in
            state.attempts += 1
            return (state.attempts, state.offline)
        }
        recorder.write(socket: index, event: "open", fields: ["loopback": .bool(isLoopback)])
        guard !offline else {
            recorder.write(socket: index, event: "open-failed", fields: ["reason": .string("offline")])
            throw GatewaySocketClosed(code: GatewaySocketClosed.abnormalClosure, reason: "offline")
        }
        let socket: NIOGatewaySocket
        do {
            socket = try await base.openSocket(url)
        } catch {
            recorder.write(socket: index, event: "open-failed", fields: ["reason": .string("connect failed")])
            throw error
        }
        state.withLock { $0.current = (index, socket) }
        return RecordedSocket(base: socket, index: index, transport: self)
    }

    /// While offline, every new socket fails at once.
    func setOffline(_ isOffline: Bool) {
        state.withLock { $0.offline = isOffline }
        recorder.write(socket: 0, event: isOffline ? "offline" : "online")
    }

    /// Closes the newest socket's connection with no close frame.
    func cut() {
        let current = state.withLock { state in
            defer { state.current = nil }
            return state.current
        }
        guard let current else { return }
        recorder.write(socket: current.index, event: "cut")
        current.socket.drop()
    }

    // MARK: Checks

    /// Every `connect` the gateway refused, in order.
    var refusals: [ConnectRefusal] {
        frames.compactMap { recorded in
            guard recorded.direction == .received, recorded.type == "res",
                  recorded.id?.hasPrefix(GatewayMethod.connect + "-") == true,
                  recorded.frame["ok"]?.bool == false
            else { return nil }
            let details = recorded.frame["error"]?["details"]
            return ConnectRefusal(
                socket: recorded.socket,
                code: details?["code"]?.string ?? recorded.frame["error"]?["code"]?.string ?? "",
                requestId: details?["requestId"]?.string
            )
        }
    }

    /// The `connect` frames sent, in order.
    var connects: [RecordedFrame] {
        frames.filter { $0.direction == .sent && $0.method == GatewayMethod.connect }
    }

    /// The payloads of the `chat.history` replies received on sockets opened after `socket`.
    func historyReplies(socketsAfter socket: Int) -> [JSON] {
        frames.compactMap { recorded in
            guard recorded.socket > socket, recorded.direction == .received, recorded.type == "res",
                  recorded.id?.hasPrefix(GatewayMethod.chatHistory + "-") == true
            else { return nil }
            return recorded.frame["payload"]
        }
    }

    /// The replies to `method` requests received on sockets opened after `socket`, as whole frames.
    func responses(_ method: String, socketsAfter socket: Int) -> [JSON] {
        frames.compactMap { recorded in
            guard recorded.socket > socket, recorded.direction == .received, recorded.type == "res",
                  recorded.id?.hasPrefix(method + "-") == true
            else { return nil }
            return recorded.frame
        }
    }

    /// The payloads of every `name` event received, in order.
    func eventPayloads(_ name: String) -> [JSON] {
        frames.compactMap { recorded in
            guard recorded.direction == .received, recorded.type == "event",
                  recorded.frame["event"]?.string == name
            else { return nil }
            return recorded.frame["payload"]
        }
    }

    /// The newest reply to a `method` request, as a whole frame.
    func lastResponse(_ method: String) -> JSON? {
        frames.last { recorded in
            recorded.direction == .received && recorded.type == "res"
                && recorded.id?.hasPrefix(method + "-") == true
        }?.frame
    }

    /// Every `chat` event received, decoded as `GatewayClient` decodes them. Unlike the client's
    /// replies, these include a run's events after another run took over.
    var chatEvents: [ChatEvent] {
        let encoder = JSONEncoder()
        let decoder = GatewayJSON.decoder()
        return frames.compactMap { recorded in
            guard recorded.direction == .received, recorded.type == "event",
                  recorded.frame["event"]?.string == "chat",
                  let payload = recorded.frame["payload"],
                  let data = try? encoder.encode(payload)
            else { return nil }
            return try? decoder.decode(ChatEvent.self, from: data)
        }
    }

    // MARK: Recording

    fileprivate func record(_ text: String, socket: Int, direction: RecordedFrame.Direction) {
        guard let json = JSON.parse(text) else {
            recorder.write(socket: socket, event: direction.rawValue, fields: [
                "unparsed": .number(Double(text.utf8.count))
            ])
            return
        }
        if let issued = json["payload"]?["auth"]?["deviceToken"]?.string {
            recorder.addSecret(issued)
        }
        let redacted = recorder.redact(json)
        state.withLock { $0.frames.append(RecordedFrame(socket: socket, direction: direction, frame: redacted)) }
        recorder.write(socket: socket, event: direction.rawValue, frame: redacted)
    }
}

/// One recorded socket.
private final class RecordedSocket: GatewaySocket, Sendable {
    let base: NIOGatewaySocket
    let index: Int
    let transport: RecordingTransport

    init(base: NIOGatewaySocket, index: Int, transport: RecordingTransport) {
        self.base = base
        self.index = index
        self.transport = transport
    }

    func send(_ text: String) async throws {
        transport.record(text, socket: index, direction: .sent)
        try await base.send(text)
    }

    func receive() async throws -> String {
        do {
            let text = try await base.receive()
            transport.record(text, socket: index, direction: .received)
            return text
        } catch let closed as GatewaySocketClosed {
            transport.recorder.write(socket: index, event: "closed", fields: [
                "code": .number(Double(closed.code)),
                "reason": .string(closed.reason)
            ])
            throw closed
        }
    }

    func close(code: Int, reason: String) async {
        transport.recorder.write(socket: index, event: "close", fields: [
            "code": .number(Double(code)),
            "reason": .string(reason)
        ])
        await base.close(code: code, reason: reason)
    }
}
