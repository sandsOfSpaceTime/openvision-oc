// OpenVision OC - PocketBriefingTests.swift
// Messages you didn't ask for, such as the morning brief (docs/fork/DECISIONS.md 136): spoken after their
// own sound, in your ears only, and never over you. Otherwise they stay in Chat and History.

import AVFoundation
import OVCore
import XCTest
@testable import OpenVision

@MainActor
final class PocketBriefingTests: XCTestCase {
    private static let brief = "You have two meetings. The premium mapping is due at five."
    private static let sentences = ["You have two meetings.", "The premium mapping is due at five."]

    private let rig = PocketRig()
    private var pocketMode: PocketModeController { rig.pocketMode }
    /// The gateway's frames, in order.
    private var seq = 0

    override func tearDown() async throws {
        rig.tearDown()
    }

    /// Armed, with the glasses on.
    private func armed() async throws -> ScriptedSocket {
        wear(true)
        return try await rig.armed()
    }

    private func wear(_ isWorn: Bool?) {
        rig.glasses.send(GlassesReading(isWorn: isWorn, battery: 80))
    }

    /// The agent sends `text` in the glasses session, in a run of its own.
    private func send(
        _ text: String = PocketBriefingTests.brief, run: String? = "cron-run", on socket: ScriptedSocket
    ) async {
        seq += 1
        let before = rig.gateway.replies.count
        rig.gateway.deliverMessage(text, runId: run, id: "brief-\(seq)", seq: seq, messageSeq: seq, on: socket)
        await rig.eventually("the message") { rig.gateway.replies.count > before }
    }

    private func reply(_ text: String, run: String, state: String = "final", on socket: ScriptedSocket) {
        seq += 1
        socket.deliver(Frames.chat(seq: seq, runId: run, state: state, snapshot: text))
    }

    /// The message comes and its words begin.
    private func speaking() async throws -> ScriptedSocket {
        let socket = try await armed()
        await send(on: socket)
        await rig.pass(.milliseconds(500))
        XCTAssertEqual(rig.speaker.spoken, Self.sentences)
        return socket
    }

    /// Asks something, and checks that it is the first thing sent: no run was aborted before it.
    private func checkNothingWasAborted(on socket: ScriptedSocket) async throws {
        await rig.say("Hey Jarvis, what time is it?")
        await rig.pass(.seconds(1))
        let request = try await socket.nextRequest()
        XCTAssertEqual(request.method, "chat.send")
    }

    private func summary() -> String? {
        pocketMode.diagnosticLines.first { $0.hasPrefix("Messages you didn't ask for") }
    }

    // MARK: Spoken

    func testABriefIsSpokenAfterItsSound() async throws {
        let socket = try await armed()
        XCTAssertNil(summary())
        await send(on: socket)
        XCTAssertEqual(pocketMode.state, .speaking)
        XCTAssertEqual(rig.audio.played.last, .briefing)
        await rig.pass(.milliseconds(300))
        XCTAssertEqual(rig.speaker.spoken, [], "the sound first")
        await rig.pass(.milliseconds(200))
        XCTAssertEqual(rig.speaker.spoken, Self.sentences)
        XCTAssertEqual(pocketMode.replyText, Self.brief)
        XCTAssertEqual(rig.answers, [], "the chat has put it in History already")

        rig.speaker.finishAll()
        XCTAssertEqual(pocketMode.state, .followUp)
        XCTAssertEqual(summary(), "Messages you didn't ask for: 1 heard, 0 stopped, 0 too late")
        await rig.say("When is the first one?")
        await rig.pass(.seconds(1))
        let request = try await socket.nextRequest()
        XCTAssertEqual(request.params["message"]?.string, "[voice] When is the first one?")
        XCTAssertNil(request.params["queueMode"], "no run of yours was going on")
    }

    func testWithTheSettingOffItIsSilent() async throws {
        rig.settings.speaksBriefings = false
        let socket = try await armed()
        await send(on: socket)
        await rig.pass(.seconds(3))
        XCTAssertEqual(pocketMode.state, .armed)
        XCTAssertEqual(rig.audio.played, [.armed])
        XCTAssertEqual(rig.speaker.spoken, [])
    }

    func testMessagesThatAreNotForYouAreNotSpoken() async throws {
        let socket = try await armed()
        await send("\u{2699}\u{FE0F} Agent was aborted.", on: socket)
        await send("Unknown command.", run: nil, on: socket)
        await rig.pass(.seconds(3))
        XCTAssertEqual(rig.speaker.spoken, [])
    }

    /// The gateway sends each reply's own message too, just before its final.
    func testAReplyIsNotSpokenAgainAsAMessage() async throws {
        let socket = try await armed()
        let run = try await rig.ask("Hey Jarvis, what's on today?", on: socket)
        await send(run: run, on: socket)
        reply(Self.brief, run: run, on: socket)
        await rig.eventually("the reply") { rig.speaker.spoken == Self.sentences }
        rig.speaker.finishAll()
        await send(run: "another-id", on: socket)
        await rig.pass(.seconds(9))
        XCTAssertEqual(rig.speaker.spoken, Self.sentences)
    }

    // MARK: Waiting

    func testItWaitsForTheEndOfYourTurn() async throws {
        let socket = try await armed()
        let run = try await rig.ask("Hey Jarvis, tell me a story", on: socket)
        await send(on: socket)
        await rig.pass(.seconds(2))
        XCTAssertEqual(rig.speaker.spoken, [])
        reply("The end.", run: run, on: socket)
        await rig.eventually("the reply") { rig.speaker.spoken == ["The end."] }
        rig.speaker.finishAll()
        XCTAssertEqual(pocketMode.state, .followUp)
        await rig.pass(.seconds(5))
        XCTAssertEqual(rig.speaker.spoken, ["The end."], "you may still ask something")
        await rig.pass(.seconds(3))
        XCTAssertEqual(rig.speaker.spoken, ["The end."] + Self.sentences)
    }

    func testItIsNotSpokenOverSomebody() async throws {
        let socket = try await armed()
        rig.audio.events.speechStarted()
        await send(on: socket)
        await rig.pass(.seconds(3))
        XCTAssertEqual(rig.speaker.spoken, [])
        rig.audio.events.speechEnded()
        await rig.pass(.seconds(2))
        XCTAssertEqual(rig.speaker.spoken, Self.sentences)
    }

    func testItIsNeverSpokenOnTheLoudspeaker() async throws {
        let socket = try await armed()
        rig.audio.isPrivate = false
        await send(on: socket)
        await rig.pass(.seconds(10))
        XCTAssertEqual(rig.speaker.spoken, [])
        XCTAssertEqual(rig.audio.played, [.armed])
        XCTAssertEqual(
            summary(),
            "Messages you didn't ask for: 0 heard, 0 stopped, 0 too late, 1 waiting for the glasses or another headset"
        )
        rig.audio.isPrivate = true
        await rig.pass(.seconds(2))
        XCTAssertEqual(rig.speaker.spoken, Self.sentences)
    }

    func testItWaitsUntilTheGlassesSayTheyAreWorn() async throws {
        let socket = try await rig.armed()
        await send(on: socket)
        await rig.pass(.seconds(2))
        XCTAssertEqual(rig.speaker.spoken, [], "they don't say")
        wear(true)
        await rig.pass(.seconds(2))
        XCTAssertEqual(rig.speaker.spoken, Self.sentences)
    }

    func testAfterTenMinutesItStaysInTheChat() async throws {
        let socket = try await armed()
        rig.audio.isPrivate = false
        await send(on: socket)
        for _ in 0..<61 {
            await rig.settle()
            rig.gateway.clock.advance(by: .seconds(10))
            await rig.settle()
        }
        rig.audio.isPrivate = true
        await rig.pass(.seconds(3))
        XCTAssertEqual(rig.speaker.spoken, [])
        XCTAssertEqual(summary(), "Messages you didn't ask for: 0 heard, 0 stopped, 1 too late")
    }

    /// After a reconnect the app reads what it missed: the morning's brief must not come at noon.
    func testAMessageFromBeforeALongLossIsNotSpoken() async throws {
        _ = try await armed()
        let missed = GatewayReply(origin: nil, reply: .sessionMessage(ChatSessionMessage(
            messageId: "missed", runId: "cron-run", text: Self.brief, wasMissed: true
        )))
        rig.gateway.service.replies.send(missed)
        await rig.pass(.seconds(2))
        XCTAssertEqual(rig.speaker.spoken, [], "nobody knows how old it is")

        pocketMode.briefings.connectionLost = rig.now - .seconds(60)
        rig.gateway.service.replies.send(missed)
        await rig.pass(.seconds(2))
        XCTAssertEqual(rig.speaker.spoken, Self.sentences, "a minute at most")
        rig.speaker.finishAll()
        await rig.pass(.seconds(8))

        pocketMode.briefings.connectionLost = rig.now - .seconds(3_600)
        rig.gateway.service.replies.send(missed)
        await rig.pass(.seconds(2))
        XCTAssertEqual(rig.speaker.spoken, Self.sentences)
        XCTAssertEqual(summary(), "Messages you didn't ask for: 1 heard, 0 stopped, 2 too late")
    }

    func testALossIsRemembered() async throws {
        let socket = try await armed()
        await rig.pass(.seconds(5))
        let before = rig.now
        socket.drop()
        await rig.eventually("the loss") { !pocketMode.machine.isConnected }
        XCTAssertEqual(pocketMode.briefings.connectionLost, before)
    }

    // MARK: Cut short

    /// D48.
    func testStopEndsOnlyTheSound() async throws {
        let socket = try await speaking()
        await rig.pass(.seconds(2))
        await rig.say("Stop")
        XCTAssertEqual(pocketMode.state, .armed)
        XCTAssertTrue(rig.speaker.isIdle)
        await rig.pass(.seconds(5))
        XCTAssertEqual(rig.speaker.spoken, Self.sentences, "not again")
        XCTAssertEqual(summary(), "Messages you didn't ask for: 0 heard, 1 stopped, 0 too late")
        try await checkNothingWasAborted(on: socket)
    }

    func testAQuestionInterruptsIt() async throws {
        let socket = try await speaking()
        await rig.pass(.seconds(2))
        try await checkNothingWasAborted(on: socket)
        XCTAssertEqual(rig.questions, ["what time is it?"])
    }

    func testStoppingItInItsFirstMomentKeepsItSilent() async throws {
        let socket = try await armed()
        await send(on: socket)
        await rig.pass(.milliseconds(200))
        pocketMode.stop(.button)
        await rig.pass(.seconds(2))
        XCTAssertEqual(rig.speaker.spoken, [])
    }

    func testTakingTheGlassesOffHushesItAtOnce() async throws {
        _ = try await speaking()
        rig.audio.usesGlasses = false
        wear(false)
        XCTAssertTrue(rig.speaker.isIdle)
        XCTAssertEqual(pocketMode.state, .armed, "another microphone goes on")
        await rig.pass(.seconds(5))
        XCTAssertEqual(rig.speaker.spoken, Self.sentences)
        wear(true)
        await rig.pass(.seconds(2))
        XCTAssertEqual(rig.speaker.spoken, Self.sentences + Self.sentences, "from the start")
    }

    /// The glasses' Bluetooth goes: the rest must not come out of the phone.
    func testARouteChangeHushesItAtOnce() async throws {
        _ = try await speaking()
        rig.audio.isPrivate = false
        rig.audio.events.routeChanged()
        XCTAssertTrue(rig.speaker.isIdle)
        await rig.pass(.seconds(5))
        XCTAssertEqual(rig.speaker.spoken, Self.sentences)
        rig.audio.isPrivate = true
        await rig.pass(.seconds(2))
        XCTAssertEqual(rig.speaker.spoken, Self.sentences + Self.sentences)
    }

    func testARouteChangeLeavesYourOwnReplyAlone() async throws {
        let socket = try await armed()
        let run = try await rig.ask("Hey Jarvis, tell me a story", on: socket)
        reply("One is here. Two is next. ", run: run, state: "delta", on: socket)
        await rig.eventually("speaking") { pocketMode.state == .speaking }
        rig.audio.events.routeChanged()
        wear(nil)
        XCTAssertEqual(pocketMode.state, .speaking)
        XCTAssertFalse(rig.speaker.isIdle)
    }

    func testAfterACallItComesAgain() async throws {
        _ = try await speaking()
        rig.audio.events.interruptionBegan()
        XCTAssertEqual(pocketMode.state, .paused(.interruption))
        await rig.pass(.seconds(3))
        rig.audio.events.interruptionEnded()
        await rig.eventually("armed") { pocketMode.state == .armed }
        rig.speaker.finishAll()
        await rig.pass(.seconds(2))
        XCTAssertEqual(rig.speaker.spoken, Self.sentences + ["Listening again."] + Self.sentences)
    }

    // MARK: Where the sound goes

    func testOnlyHeadsetsArePrivate() {
        func isPrivate(_ ports: (AVAudioSession.Port, String)...) -> Bool {
            PocketAudioSession.areHeadsets(ports.map { (type: $0.0, name: $0.1) })
        }
        XCTAssertTrue(isPrivate((.bluetoothHFP, "Ray-Ban | Meta")))
        XCTAssertTrue(isPrivate((.headphones, "Headphones")))
        XCTAssertTrue(isPrivate((.bluetoothLE, "Hearing aids")))
        XCTAssertTrue(isPrivate((.bluetoothA2DP, "Ray-Ban | Meta")))
        XCTAssertFalse(isPrivate((.bluetoothA2DP, "Kitchen speaker")))
        for port in [AVAudioSession.Port.builtInSpeaker, .builtInReceiver, .carAudio, .airPlay, .HDMI, .usbAudio] {
            XCTAssertFalse(isPrivate((port, "Meta")), port.rawValue)
        }
        XCTAssertFalse(isPrivate((.headphones, "Headphones"), (.builtInSpeaker, "Speaker")))
        XCTAssertFalse(isPrivate())
    }
}
