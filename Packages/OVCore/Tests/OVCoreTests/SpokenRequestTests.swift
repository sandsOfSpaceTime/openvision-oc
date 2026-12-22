// OpenVision OC - SpokenRequestTests.swift
// The tag on spoken requests: sent, and never shown, in Chat or in the gateway's history
// (docs/fork/DECISIONS.md 105).

import Foundation
@testable import OVCore
import Testing

struct SpokenRequestTests {
    @Test("A tagged request reads as it was said; other brackets stay")
    func tags() {
        #expect(SpokenRequest.tagged("what's on today?") == "[voice] what's on today?")
        #expect(SpokenRequest.untagged("[voice] what's on today?") == "what's on today?")
        #expect(SpokenRequest.untagged("what's on today?") == "what's on today?")
        #expect(SpokenRequest.untagged("What does [voice] mean?") == "What does [voice] mean?")
        #expect(SpokenRequest.untagged("[draft] note") == "[draft] note")
    }

    @Test("The transcript shows a spoken turn without its tag, also after a retry")
    func transcript() {
        let turn = ChatTurn(sessionKey: "s", message: SpokenRequest.tagged("add a task"))
        var transcript = ChatTranscript()
        transcript.send(turn)
        transcript.failed(turn, message: "Offline.")
        transcript.send(turn)
        #expect(transcript.messages.map(\.text) == ["add a task"])
        #expect(turn.params.message == "[voice] add a task", "it is still sent with it")
    }

    @Test("Messages read back from the gateway lose the tag, and only yours", arguments: [
        #"{"role":"user","content":"[voice] add a task"}"#,
        #"{"role":"user","text":"[voice] add a task"}"#,
        #"{"role":"user","content":[{"type":"text","text":"[voice] add a task"}]}"#
    ])
    func history(json: String) throws {
        let read = try JSONDecoder().decode(LenientChatMessage.self, from: Data(json.utf8)).message
        let message = try #require(read)
        #expect(message.text == "add a task")
        #expect(message.contentText == "add a task")

        let theirs = json.replacingOccurrences(of: "user", with: "assistant")
        let reply = try JSONDecoder().decode(LenientChatMessage.self, from: Data(theirs.utf8)).message
        #expect(reply?.text == "[voice] add a task")
    }
}
