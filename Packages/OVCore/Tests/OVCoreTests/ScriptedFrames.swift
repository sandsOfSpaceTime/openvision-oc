// OpenVision OC - ScriptedFrames.swift
// Frames a gateway sends, built to order for the tests. Needs no fixture files, so the app's tests
// compile this file too (project.yml), with ScriptedTransport, TestClock and JSONValue.

import Foundation
import OVCore

/// Frames the gateway sends.
enum Frames {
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
            "sessionKey": GatewayClient.defaultSessionKey,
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

    /// A `session.message` event carrying an assistant message, as the gateway sends one the agent
    /// wrote with the message tool.
    static func sessionMessage(
        seq: Int,
        text: String,
        runId: String?,
        messageId: String,
        messageSeq: Int,
        session: String = GatewayClient.defaultSessionKey
    ) -> String {
        var metadata: [String: Any] = ["id": messageId, "seq": messageSeq]
        metadata["runId"] = runId
        var payload: [String: Any] = [
            "sessionKey": session,
            "messageId": messageId,
            "messageSeq": messageSeq,
            "message": ["role": "assistant", "content": [["type": "text", "text": text]], "__openclaw": metadata]
        ]
        payload["runId"] = runId
        return json(["type": "event", "event": "session.message", "seq": seq, "payload": payload])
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
        display: [String]? = nil,
        replace: Bool = false,
        session: String = GatewayClient.defaultSessionKey
    ) -> String {
        var payload: [String: Any] = ["runId": runId, "sessionKey": session, "state": state]
        payload["deltaText"] = deltaText
        if let snapshot {
            var message: [String: Any] = ["role": "assistant", "content": [["type": "text", "text": snapshot]]]
            // The live bubble's tail, as server-chat.ts sends it: explicitly empty once published.
            message["openclawDisplayContent"] = display.map { $0.map { ["type": "text", "text": $0] } }
            payload["message"] = message
        }
        if replace {
            payload["replace"] = true
        }
        var frame: [String: Any] = ["type": "event", "event": "chat", "payload": payload]
        frame["seq"] = seq
        return json(frame)
    }

    static func json(_ object: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        return String(bytes: data, encoding: .utf8) ?? ""
    }
}
