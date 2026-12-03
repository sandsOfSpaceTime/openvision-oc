// OpenVision OC - GatewayFramesTests.swift
// Frames in and out: the frames in Tests/Vectors/frames, recorded from the contract test's
// 2026.11.3 gateway (docs/fork/DECISIONS.md 48), decode, and requests encode as the gateway
// expects. connect-errors-unrecorded.json is written by hand.

import Foundation
import OVCore
import Testing

struct GatewayFramesTests {
    @Test("connect.challenge routes as an event and decodes; its extra fields are ignored")
    func challenge() throws {
        let data = try Fixtures.data("frames/connect-challenge.json")
        let header = try GatewayJSON.decoder().decode(FrameHeader.self, from: data)
        #expect(header.type == "event")
        #expect(header.event == GatewayEventName.connectChallenge)
        let frame = try GatewayJSON.decoder().decode(EventFrame<ConnectChallenge>.self, from: data)
        let expected = ConnectChallenge(nonce: "00000000-0000-4000-8000-000000000001", issuedAtMs: 1_737_264_000_000)
        #expect(frame.payload == expected)
    }

    @Test("hello-ok gives the device token, the scopes and the connection's limits")
    func helloOk() throws {
        let data = try Fixtures.data("frames/hello-ok.json")
        let header = try GatewayJSON.decoder().decode(FrameHeader.self, from: data)
        #expect(header.type == "res")
        #expect(header.id == "connect-1")
        let frame = try GatewayJSON.decoder().decode(ResponseFrame<HelloOk>.self, from: data)
        #expect(frame.isOk)
        #expect(frame.error == nil)
        let hello = try #require(frame.payload)
        #expect(hello.protocolVersion == 4)
        #expect(hello.server.version == "2026.11.3")
        #expect(hello.auth.deviceToken == "test-device-token")
        #expect(hello.auth.method == "token")
        #expect(hello.auth.role == "operator")
        #expect(hello.auth.scopes == ["operator.read", "operator.write"])
        #expect(hello.policy.tickIntervalMs == 30_000)
        #expect(hello.policy.maxPayload == 26_214_400)
        #expect(hello.policy.maxBufferedBytes == 52_428_800)
        #expect(hello.policy.attachments?.maxImageBytes == 6_291_456)
    }

    @Test("Recorded connect failures decode with their detail codes, request id and next step")
    func connectErrors() throws {
        let frames = try Fixtures.decode([ResponseFrame<HelloOk>].self, from: "frames/connect-errors.json")
        #expect(frames.allSatisfy { !$0.isOk && $0.payload == nil })
        let errors = frames.compactMap(\.error)
        try #require(errors.count == 3)
        #expect(errors.map(\.details?.code) == [.pairingRequired, .authTokenMismatch, .authDeviceTokenMismatch])
        #expect(errors[0].code == "NOT_PAIRED")
        #expect(errors[0].details?.requestId == "test-request-1")
        #expect(errors[0].details?.reason == "not-paired")
        #expect(errors[0].details?.pauseReconnect == nil)
        #expect(errors[0].details?.recommendedNextStep == nil)
        #expect(errors[1].details?.recommendedNextStep == "retry_with_device_token")
        #expect(errors[2].details?.recommendedNextStep == "update_auth_credentials")
        #expect(errors.allSatisfy { $0.retryable == nil && $0.retryAfterMs == nil })
    }

    @Test("The hand-written connect failures a loopback gateway can't produce decode with their retry hints")
    func unrecordedConnectErrors() throws {
        let frames = try Fixtures.decode([ResponseFrame<HelloOk>].self, from: "frames/connect-errors-unrecorded.json")
        let errors = frames.compactMap(\.error)
        try #require(errors.count == 3)
        #expect(errors.map(\.details?.code) == [.authRateLimited, .operatorAccessDenied, nil])
        #expect(errors[0].retryable == true)
        #expect(errors[0].retryAfterMs == 60_000)
        #expect(errors[1].code == "FORBIDDEN")
        #expect(errors[2].retryAfterMs == 2_000)
    }

    @Test("Error details read leniently: a new code, fields of the wrong type, details that aren't an object")
    func lenientDetails() throws {
        let json = """
        [
          {"code": "X", "message": "m", "details": {"code": "SOMETHING_NEW", "requestId": 42, "pauseReconnect": "no"}},
          {"code": "X", "message": "m", "details": "not an object"},
          {"code": "X", "message": "m", "details": null}
        ]
        """
        let errors = try GatewayJSON.decoder().decode([GatewayErrorShape].self, from: Data(json.utf8))
        try #require(errors.count == 3)
        #expect(errors[0].details?.code == ConnectErrorCode(rawValue: "SOMETHING_NEW"))
        #expect(errors[0].details?.requestId == nil)
        #expect(errors[0].details?.pauseReconnect == nil)
        #expect(errors[1].details != nil)
        #expect(errors[1].details?.code == nil)
        #expect(errors[2].details == nil)
    }

    @Test("A request encodes as type req, with its id, method and params")
    func requestFrame() throws {
        let frame = RequestFrame(
            id: "abort-1",
            method: GatewayMethod.chatAbort,
            params: ChatAbortParams(sessionKey: "agent:main:glasses")
        )
        let json = try JSONValue.parse(GatewayJSON.encoder().encode(frame))
        #expect(json == .object([
            "type": .string("req"),
            "id": .string("abort-1"),
            "method": .string("chat.abort"),
            "params": .object(["sessionKey": .string("agent:main:glasses")])
        ]))
    }
}
