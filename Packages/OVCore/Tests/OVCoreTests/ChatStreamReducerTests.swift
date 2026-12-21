// OpenVision OC - ChatStreamReducerTests.swift
// The chat-stream rules (docs/fork/PLAN.md section 12): the first frame's snapshot plus its delta
// isn't doubled, replace replaces, final, aborted and error end the run, other sessions and older
// runs are ignored, deltas after final are dropped, a reconnect adopts the in-flight run, and live
// text wins over a later adopt (docs/fork/DECISIONS.md 46). framesRun and framesReconnect replay
// frames recorded from the contract test's gateway (decision 48).

import Foundation
import OVCore
import Testing

struct ChatStreamReducerTests {
    static let session = "agent:main:glasses"

    static func delta(
        _ runId: String,
        _ text: String,
        replace: Bool = false,
        snapshot: String? = nil,
        session: String = session
    ) -> ChatStreamReducer.Input {
        let message = snapshot.map { ChatMessage(role: "assistant", text: $0) }
        return .event(ChatEvent(
            runId: runId,
            sessionKey: session,
            kind: .delta(text: text, replace: replace, snapshot: message)
        ))
    }

    static func event(_ runId: String, _ kind: ChatEvent.Kind) -> ChatStreamReducer.Input {
        .event(ChatEvent(runId: runId, sessionKey: session, kind: kind))
    }

    static func run(_ inputs: [ChatStreamReducer.Input]) -> [ChatStreamReducer.Output?] {
        var reducer = ChatStreamReducer(sessionKey: session)
        return inputs.map { reducer.reduce($0) }
    }

    @Test("The first frame's snapshot already holds its delta, so the text isn't doubled")
    func snapshotNotDoubled() {
        #expect(Self.run([Self.delta("run-1", "Hello", snapshot: "Hello")]) == [
            .text(runId: "run-1", fullText: "Hello")
        ])
    }

    @Test("replace replaces the whole text, and an identical text reports nothing")
    func replaceReplaces() {
        #expect(Self.run([
            Self.delta("run-1", "Hello wrld", snapshot: "Hello wrld"),
            Self.delta("run-1", "Hello world", replace: true),
            Self.delta("run-1", "Hello world", replace: true),
            Self.delta("run-1", "!")
        ]) == [
            .text(runId: "run-1", fullText: "Hello wrld"),
            .text(runId: "run-1", fullText: "Hello world"),
            nil,
            .text(runId: "run-1", fullText: "Hello world!")
        ])
    }

    @Test("final, aborted and error end the run with its last text")
    func terminalEvents() {
        let started = Self.delta("run-1", "Half a", snapshot: "Half a")
        #expect(Self.run([started, Self.event("run-1", .final(nil))]) == [
            .text(runId: "run-1", fullText: "Half a"),
            .ended(runId: "run-1", outcome: .final, text: "Half a")
        ])
        #expect(Self.run([started, Self.event("run-1", .aborted(nil))]) == [
            .text(runId: "run-1", fullText: "Half a"),
            .ended(runId: "run-1", outcome: .aborted, text: "Half a")
        ])
        #expect(Self.run([started, Self.event("run-1", .error(errorMessage: "Model overloaded"))]) == [
            .text(runId: "run-1", fullText: "Half a"),
            .ended(runId: "run-1", outcome: .error(message: "Model overloaded"), text: "Half a")
        ])
        let complete = ChatMessage(role: "assistant", text: "Half a sentence.")
        #expect(Self.run([started, Self.event("run-1", .final(complete))]) == [
            .text(runId: "run-1", fullText: "Half a"),
            .ended(runId: "run-1", outcome: .final, text: "Half a sentence.")
        ])
    }

    @Test("After a run ends, its deltas, snapshots and a late adopt are all dropped")
    func endedRunIgnored() {
        #expect(Self.run([
            Self.delta("run-1", "Done", snapshot: "Done"),
            Self.event("run-1", .final(nil)),
            Self.delta("run-1", " again"),
            Self.delta("run-1", "Done again", snapshot: "Done again"),
            Self.delta("run-1", "Redo", replace: true),
            Self.event("run-1", .final(nil)),
            .adopt(ChatInFlightRun(runId: "run-1", text: "Done"))
        ]) == [
            .text(runId: "run-1", fullText: "Done"),
            .ended(runId: "run-1", outcome: .final, text: "Done"),
            nil,
            nil,
            nil,
            nil,
            nil
        ])
    }

    @Test("Events for another session are ignored, even with the same run id")
    func otherSessionIgnored() {
        #expect(Self.run([
            Self.delta("run-1", "Elsewhere", snapshot: "Elsewhere", session: "agent:main:desk"),
            Self.delta("run-1", "Here", snapshot: "Here"),
            Self.delta("run-1", " too", session: "agent:main:desk")
        ]) == [
            nil,
            .text(runId: "run-1", fullText: "Here"),
            nil
        ])
    }

    @Test("A new run id takes over, and the run it replaced is ignored from then on")
    func newRunTakesOver() {
        #expect(Self.run([
            Self.delta("run-1", "Old", snapshot: "Old"),
            Self.delta("run-2", "New", snapshot: "New"),
            Self.delta("run-1", " and more"),
            Self.event("run-1", .aborted(nil)),
            Self.delta("run-2", " answer")
        ]) == [
            .text(runId: "run-1", fullText: "Old"),
            .text(runId: "run-2", fullText: "New"),
            nil,
            nil,
            .text(runId: "run-2", fullText: "New answer")
        ])
    }

    @Test("An append with no baseline asks for one; adopting the in-flight run resumes it")
    func baselineAndAdopt() {
        #expect(Self.run([
            Self.delta("run-1", " meeting is at"),
            Self.delta("run-1", ""),
            .adopt(ChatInFlightRun(runId: "run-1", text: "Your first meeting is at")),
            Self.delta("run-1", " 10.")
        ]) == [
            .needsBaseline(runId: "run-1"),
            .needsBaseline(runId: "run-1"),
            .text(runId: "run-1", fullText: "Your first meeting is at"),
            .text(runId: "run-1", fullText: "Your first meeting is at 10.")
        ])
    }

    @Test("An empty append to a known run changes nothing")
    func emptyAppend() {
        #expect(Self.run([
            Self.delta("run-1", "Hi", snapshot: "Hi"),
            Self.delta("run-1", "")
        ]) == [
            .text(runId: "run-1", fullText: "Hi"),
            nil
        ])
    }

    @Test("After a reset (a new socket), the next append asks for a baseline")
    func resetNeedsBaseline() {
        #expect(Self.run([
            Self.delta("run-1", "Before", snapshot: "Before"),
            .reset,
            Self.delta("run-1", " after"),
            .adopt(ChatInFlightRun(runId: "run-1", text: "Before the drop")),
            Self.delta("run-1", ", after")
        ]) == [
            .text(runId: "run-1", fullText: "Before"),
            nil,
            .needsBaseline(runId: "run-1"),
            .text(runId: "run-1", fullText: "Before the drop"),
            .text(runId: "run-1", fullText: "Before the drop, after")
        ])
    }

    @Test("status events and unknown states don't change the text")
    func statusIgnored() {
        #expect(Self.run([
            Self.event("run-1", .status),
            Self.event("run-1", .unknown(state: "thinking")),
            Self.delta("run-1", "Hi", snapshot: "Hi")
        ]) == [
            nil,
            nil,
            .text(runId: "run-1", fullText: "Hi")
        ])
    }

    @Test("Live text wins: an adopt after a live frame set the text, or for another run, changes nothing")
    func liveTextWins() {
        #expect(Self.run([
            .reset,
            Self.delta("run-1", " in", snapshot: "It is 9.30 in"),
            .adopt(ChatInFlightRun(runId: "run-1", text: "It is 9.30 in Chen")),
            Self.delta("run-1", " Chennai."),
            .adopt(ChatInFlightRun(runId: "run-2", text: "Another run"))
        ]) == [
            nil,
            .text(runId: "run-1", fullText: "It is 9.30 in"),
            nil,
            .text(runId: "run-1", fullText: "It is 9.30 in Chennai."),
            nil
        ])
    }

    @Test("An adopt after a reset fills the baseline, and live frames take it from there")
    func adoptAfterReset() {
        #expect(Self.run([
            Self.delta("run-1", "It is", snapshot: "It is"),
            .reset,
            .adopt(ChatInFlightRun(runId: "run-1", text: "It is 9.30")),
            Self.delta("run-1", " in", snapshot: "It is 9.30 in")
        ]) == [
            .text(runId: "run-1", fullText: "It is"),
            nil,
            .text(runId: "run-1", fullText: "It is 9.30"),
            .text(runId: "run-1", fullText: "It is 9.30 in")
        ])
    }

    @Test("A run finished from history ignores its later events and lets the current run go on")
    func finishedRun() {
        var reducer = ChatStreamReducer(sessionKey: Self.session)
        _ = reducer.reduce(Self.delta("run-2", "Next", snapshot: "Next"))
        #expect(reducer.reduce(.finished(runId: "run-1")) == nil)
        #expect(reducer.hasEnded("run-1"))
        #expect(reducer.currentRunId == "run-2")
        #expect(reducer.reduce(Self.event("run-1", .final(nil))) == nil)
        #expect(reducer.reduce(Self.delta("run-2", " up")) == .text(runId: "run-2", fullText: "Next up"))
        #expect(reducer.reduce(.finished(runId: "run-2")) == nil)
        #expect(reducer.currentRunId == nil)
    }

    @Test("Only the most recent ended runs are remembered")
    func boundedMemory() {
        var reducer = ChatStreamReducer(sessionKey: Self.session, endedRunLimit: 2)
        for runId in ["run-1", "run-2", "run-3"] {
            _ = reducer.reduce(Self.event(runId, .final(nil)))
        }
        #expect(reducer.reduce(Self.delta("run-3", "late", snapshot: "late")) == nil)
        #expect(reducer.reduce(Self.delta("run-1", "forgotten", snapshot: "forgotten")) == .text(
            runId: "run-1",
            fullText: "forgotten"
        ))
    }

    // MARK: Finals with no text (docs/fork/DECISIONS.md 93)

    /// The chat events among recorded frames, decoded.
    static func chatEvents(_ name: String, key: String? = nil) throws -> [ChatEvent] {
        let file = try JSONSerialization.jsonObject(with: Fixtures.data("frames/\(name)"))
        let value = key.map { (file as? [String: Any])?[$0] as Any } ?? file
        let frames = (value as? [[String: Any]]) ?? [value as? [String: Any]].compactMap { $0 }
        return try frames.filter { $0["event"] as? String == "chat" }.map { frame in
            let data = try JSONSerialization.data(withJSONObject: frame)
            return try #require(try GatewayJSON.decoder().decode(EventFrame<ChatEvent>.self, from: data).payload)
        }
    }

    @Test("An empty final keeps the last text that streamed, through the empty replace before it")
    func emptyFinalKeepsStreamedText() {
        #expect(Self.run([
            Self.delta("run-1", "Half a", snapshot: "Half a"),
            Self.delta("run-1", "", replace: true),
            Self.event("run-1", .final(ChatMessage(role: "assistant", text: "")))
        ]) == [
            .text(runId: "run-1", fullText: "Half a"),
            .text(runId: "run-1", fullText: ""),
            .ended(runId: "run-1", outcome: .final, text: "Half a")
        ])
        #expect(Self.run([Self.event("run-1", .final(nil))]) == [.ended(runId: "run-1", outcome: .final, text: "")])
    }

    @Test("The recorded preamble run keeps its streamed text: the final's display tail is explicitly empty")
    func preambleKeepsStreamedText() throws {
        let events = try Self.chatEvents("preamble-run.json")
        var reducer = ChatStreamReducer(sessionKey: Self.session)
        let outputs = events.compactMap { reducer.reduce(.event($0)) }
        #expect(outputs == [
            .text(runId: "test-run-1", fullText: "Counting the words first."),
            .text(runId: "test-run-1", fullText: ""),
            .ended(runId: "test-run-1", outcome: .final, text: "Counting the words first.")
        ])
        var finals: [ChatMessage?] = []
        for event in events {
            if case let .final(message) = event.kind {
                finals.append(message)
            }
        }
        // The run's two finals: the first carries the message, the second none.
        #expect(finals.count == 2)
        #expect(finals.first??.shape?.description
            == "role assistant, text from display, content [text 25], display [], truncated no")
    }

    @Test("A final with empty content reads its display content (synthetic frame, server-chat.ts's shape)")
    func finalReadsDisplayContent() throws {
        let events = try Self.chatEvents("final-display-content-synthetic.json", key: "frame")
        let final = try #require(events.first)
        guard case let .final(message) = final.kind else {
            Issue.record("not a final")
            return
        }
        let text = try #require(message?.text)
        #expect(!text.isEmpty)
        #expect(message?.shape?.source == ChatMessageShape.Source.displayContent)
        #expect(message?.shape?.content == ChatMessageShape.Parts.blocks([]))
        #expect(Self.run([
            Self.delta(final.runId, "Count", snapshot: "Count"),
            .event(final)
        ]) == [
            .text(runId: final.runId, fullText: "Count"),
            .ended(runId: final.runId, outcome: .final, text: text)
        ])
    }
}

/// A stream that stopped short of its final (docs/fork/DECISIONS.md 98). Build 4.1's log showed
/// finals whose display list was empty and whose content ran past the text that had streamed.
struct ShortStreamTests {
    private typealias Base = ChatStreamReducerTests

    @Test("The recorded run, its last deltas lost: the final's content, which carries on from them, ends it")
    func finalContentCompletesAShortStream() throws {
        let events = try Base.chatEvents("chat-run.json")
        guard case let .final(message) = events.last?.kind, let final = events.last else {
            Issue.record("the recording should end with a final")
            return
        }
        // The final's display list is empty and its content holds the whole answer.
        #expect(message?.text == "")
        #expect(message?.contentText == Fixtures.cannedAnswer)
        // Leave out the last five words' deltas, as the gateway's throttle did on the phone.
        let words = events.indices.filter { index in
            guard case let .delta(text, replace, _) = events[index].kind else { return false }
            return !replace && !text.isEmpty
        }
        let lost = Set(words.suffix(5))
        let kept = events.indices.filter { !lost.contains($0) }.map { ChatStreamReducer.Input.event(events[$0]) }
        let outputs = Base.run(kept).compactMap { $0 }
        let streamed = outputs.compactMap { output -> String? in
            if case let .text(_, text) = output, !text.isEmpty { text } else { nil }
        }.last ?? ""
        #expect(streamed.count < Fixtures.cannedAnswer.count)
        #expect(Fixtures.cannedAnswer.hasPrefix(streamed))
        #expect(outputs.last == .ended(runId: final.runId, outcome: .final, text: Fixtures.cannedAnswer))
    }

    @Test("A final's content that doesn't carry on from what streamed leaves what streamed")
    func otherContentKeepsTheStream() {
        let streamed = [Base.delta("run-1", "Half a", snapshot: "Half a"), Base.delta("run-1", "", replace: true)]
        let elsewhere = ChatMessage(role: "assistant", text: "", contentText: "Something else.")
        #expect(Base.run(streamed + [Base.event("run-1", .final(elsewhere))]).last == .some(.ended(
            runId: "run-1",
            outcome: .final,
            text: "Half a"
        )))
        let longer = ChatMessage(role: "assistant", text: "", contentText: "  Half a sentence.\n")
        #expect(Base.run(streamed + [Base.event("run-1", .aborted(longer))]).last == .some(.ended(
            runId: "run-1",
            outcome: .aborted,
            text: "  Half a sentence.\n"
        )))
        // With nothing streamed, the content is the reply.
        #expect(Base.run([Base.event("run-1", .final(longer))]) == [.ended(
            runId: "run-1",
            outcome: .final,
            text: "  Half a sentence.\n"
        )])
    }
}

/// The reducer on frames recorded from the contract test's gateway (docs/fork/DECISIONS.md 48).
struct RecordedChatStreamTests {
    private static func texts(_ outputs: [ChatStreamReducer.Output]) -> [String] {
        outputs.compactMap { output in
            if case let .text(_, text) = output { text } else { nil }
        }
    }

    private static func input(_ frame: Data) throws -> ChatStreamReducer.Input? {
        let decoder = GatewayJSON.decoder()
        if try decoder.decode(FrameHeader.self, from: frame).type == "res" {
            let page = try decoder.decode(ResponseFrame<ChatHistoryPage>.self, from: frame).payload
            return page?.inFlightRun.map { .adopt($0) }
        }
        return try decoder.decode(EventFrame<ChatEvent>.self, from: frame).payload.map { .event($0) }
    }

    @Test("A recorded run: snapshot not doubled, appends grow it, the gateway's empty replace retracts it, final")
    func framesRun() throws {
        let frames = try Fixtures.decode([EventFrame<ChatEvent>].self, from: "frames/chat-run.json")
        var reducer = ChatStreamReducer(sessionKey: "agent:main:glasses")
        let outputs = try frames.compactMap { frame in reducer.reduce(.event(try #require(frame.payload))) }
        let answer = Fixtures.cannedAnswer
        let texts = Self.texts(outputs)
        // Word by word to the whole answer, then the retraction the gateway sends before final.
        let streamed = Array(texts.dropLast())
        #expect(texts.last == "")
        #expect(streamed.count >= 3)
        #expect(streamed.first == "This")
        #expect(streamed.last == answer)
        #expect(zip(streamed, streamed.dropFirst()).allSatisfy { $1.count > $0.count && $1.hasPrefix($0) })
        #expect(outputs.count == texts.count + 1)
        #expect(outputs.last == .ended(runId: "test-run-1", outcome: .final, text: answer))
    }

    @Test("A recorded drop: each socket's history and frames in arrival order end with the whole answer, undoubled")
    func framesReconnect() throws {
        var reducer = ChatStreamReducer(sessionKey: "agent:main:glasses")
        var outputs: [ChatStreamReducer.Output] = []
        for socket in try Fixtures.reconnectSockets() {
            #expect(reducer.reduce(.reset) == nil)
            for frame in socket {
                if let input = try Self.input(frame), let output = reducer.reduce(input) {
                    outputs.append(output)
                }
            }
        }
        let answer = Fixtures.cannedAnswer
        let texts = Self.texts(outputs)
        #expect(texts.allSatisfy { answer.hasPrefix($0) })
        #expect(texts.contains(answer))
        #expect(outputs.count == texts.count + 1)
        guard case let .ended(runId, outcome, text) = outputs.last else {
            Issue.record("the run didn't end")
            return
        }
        #expect(outcome == .final)
        #expect(text == answer)
        #expect(outputs.allSatisfy { output in
            if case let .text(textRun, _) = output { textRun == runId } else { true }
        })
    }
}
