// OpenVision OC - PocketModeControllerTests.swift
// Pocket mode end to end against a scripted gateway (docs/fork/PLAN.md sections 7 and 12): from the
// wake phrase to a spoken reply, follow-up, interruptions with and without voice processing, stop
// words, and every way it can fail to start.

import OVCore
import XCTest
@testable import OpenVision

@MainActor
final class PocketModeControllerTests: XCTestCase {
    private var rig: PocketRig!
    private var pocketMode: PocketModeController { rig.pocketMode }

    override func setUp() async throws {
        rig = PocketRig()
    }

    override func tearDown() async throws {
        rig.tearDown()
        rig = nil
    }

    private func delta(_ text: String, run: String, seq: Int, on socket: ScriptedSocket) {
        socket.deliver(Frames.chat(seq: seq, runId: run, state: "delta", snapshot: text))
    }

    private func final(_ text: String?, run: String, seq: Int, on socket: ScriptedSocket) {
        socket.deliver(Frames.chat(seq: seq, runId: run, state: "final", snapshot: text))
    }

    /// Asks a question and starts a two-sentence reply.
    private func speaking(_ reply: String = "One is here. Two is next. ") async throws -> (ScriptedSocket, String) {
        let socket = try await rig.armed()
        let run = try await rig.ask("Hey Jarvis, tell me a story", on: socket)
        delta(reply, run: run, seq: 1, on: socket)
        await rig.eventually("speaking") { pocketMode.state == .speaking }
        return (socket, run)
    }

    // MARK: A turn

    func testFromTheWakePhraseToASpokenReplyAndFollowUp() async throws {
        let socket = try await rig.armed()
        XCTAssertTrue(rig.gateway.service.isVoiceSessionActive)
        XCTAssertEqual(rig.recognizer.phrases, ["Hey Jarvis", "MoonShot", "LION", "FRS5", "OpenClaw"])

        await rig.say("Hey Jarvis, what time is it?")
        let request = try await socket.nextRequest()
        XCTAssertEqual(request.method, "chat.send")
        XCTAssertEqual(request.params["message"]?.string, "[voice] what time is it?")
        XCTAssertNil(request.params["queueMode"])
        rig.gateway.accept(request, on: socket)
        let run = try XCTUnwrap(request.params["idempotencyKey"]?.string)

        delta("It's **nine**. Your", run: run, seq: 1, on: socket)
        await rig.eventually("the first sentence, before the reply ends") { rig.speaker.spoken == ["It's nine."] }
        XCTAssertEqual(pocketMode.state, .speaking)
        final("It's **nine**. Your day is clear.", run: run, seq: 2, on: socket)
        await rig.eventually("the rest") { rig.speaker.spoken.count == 2 }
        XCTAssertEqual(pocketMode.state, .speaking, "until everything was heard")
        rig.speaker.finishAll()
        XCTAssertEqual(pocketMode.state, .followUp)
        XCTAssertEqual(rig.questions, ["what time is it?"])
        XCTAssertEqual(pocketMode.heardText, "what time is it?", "the tag never shows")
        XCTAssertEqual(rig.answers, ["It's **nine**. Your day is clear."])
        XCTAssertEqual(rig.audio.played, [.armed, .capturing, .sent])

        // D11: no wake phrase needed now.
        await rig.say("And tomorrow?")
        let next = try await socket.nextRequest()
        XCTAssertEqual(next.params["message"]?.string, "[voice] And tomorrow?")
        XCTAssertNil(next.params["workContext"], "only typed messages have one")

        let turn = try XCTUnwrap(pocketMode.timings.turns.first)
        XCTAssertEqual(turn.recognizer, "SpeechTranscriber en-IN")
        XCTAssertNotNil(turn.sent)
        XCTAssertNotNil(turn.firstDelta)
        XCTAssertNotNil(turn.total)
    }

    func testTheFollowUpWindowCloses() async throws {
        let (socket, run) = try await speaking()
        final("One is here. Two is next.", run: run, seq: 2, on: socket)
        await rig.eventually("the end") { rig.answers.count == 1 }
        rig.speaker.finishAll()
        XCTAssertEqual(pocketMode.state, .followUp)
        await rig.pass(.milliseconds(6_100))
        XCTAssertEqual(pocketMode.state, .armed)
        await rig.say("What is that over there")
        XCTAssertEqual(pocketMode.state, .armed, "the wake phrase is needed again")
        XCTAssertEqual(rig.questions.count, 1)
    }

    func testAPauseShorterThanTheGracePeriodDoesNotSend() async throws {
        rig.settings.gracePeriod = 1.5
        _ = try await rig.armed()
        await rig.say("Hey Jarvis, remind me")
        XCTAssertEqual(pocketMode.state, .capturing)
        rig.audio.events.speechStarted()
        await rig.pass(.seconds(1))
        XCTAssertEqual(pocketMode.state, .capturing, "you went on")
    }

    func testTheWakePhraseAndThenNothingGoesBackToArmed() async throws {
        _ = try await rig.armed()
        await rig.say("Hey Jarvis")
        XCTAssertEqual(pocketMode.state, .capturing)
        await rig.pass(.seconds(6))
        XCTAssertEqual(pocketMode.state, .armed)
        XCTAssertEqual(rig.questions, [])
    }

    func testWithoutSileroTheTranscriptEndsTheRequest() async throws {
        rig.audio.detectsSpeech = false
        let socket = try await rig.armed()
        await rig.pass(.milliseconds(500))
        rig.hear("Hey Jarvis, what time")
        await rig.pass(.seconds(1))
        rig.hear("Hey Jarvis, what time is it")
        await rig.pass(.seconds(1))
        XCTAssertEqual(pocketMode.state, .capturing)
        await rig.pass(.milliseconds(1_200))
        let request = try await socket.nextRequest()
        XCTAssertEqual(request.params["message"]?.string, "[voice] what time is it")
    }

    func testAMessageToolReplyIsSpoken() async throws {
        let socket = try await rig.armed()
        let run = try await rig.ask("Hey Jarvis, did it pass", on: socket)
        rig.gateway.deliverMessage("The tests passed.", runId: run, id: "m1", seq: 1, messageSeq: 5, on: socket)
        final(nil, run: run, seq: 2, on: socket)
        await rig.eventually("the message") { rig.speaker.spoken == ["The tests passed."] }
        XCTAssertEqual(rig.answers, ["The tests passed."])
    }

    func testAFailedRunPlaysTheErrorAndArms() async throws {
        let socket = try await rig.armed()
        let run = try await rig.ask("Hey Jarvis, try it", on: socket)
        socket.deliver(Frames.chat(seq: 1, runId: run, state: "error"))
        await rig.eventually("armed") { pocketMode.state == .armed }
        XCTAssertEqual(rig.audio.played.last, .error)
        XCTAssertEqual(rig.speaker.spoken.count, 1)
    }

    // MARK: Interruptions

    func testSpeechOverAReplyInterruptsBeforeTheRecognizerHasWords() async throws {
        let (socket, run) = try await speaking()
        rig.audio.events.speechStarted()
        await rig.pass(.milliseconds(350))
        XCTAssertEqual(pocketMode.state, .speaking, "not yet 600 ms")
        await rig.pass(.milliseconds(100))
        XCTAssertEqual(pocketMode.state, .capturing)
        XCTAssertEqual(rig.speaker.stops, 1)
        XCTAssertTrue(rig.speaker.isIdle)
        let abort = try await socket.nextRequest()
        XCTAssertEqual(abort.method, "chat.abort")
        XCTAssertEqual(abort.params["runId"]?.string, run)
        XCTAssertEqual(rig.answers, ["One is here. Two is next. "], "what came is kept once")
        XCTAssertEqual(pocketMode.bargeIns, 1)
    }

    func testWithoutVoiceProcessingAnInterruptionWaitsForWords() async throws {
        rig.audio.isVoiceProcessingOn = false
        _ = try await speaking()
        rig.audio.events.speechStarted()
        await rig.pass(.seconds(1))
        XCTAssertEqual(pocketMode.state, .speaking, "it could be the reply itself")
        rig.hear("one is here")
        XCTAssertEqual(pocketMode.state, .speaking, "it was")
        rig.hear("one is here what about Friday")
        XCTAssertEqual(pocketMode.state, .capturing)
        XCTAssertEqual(pocketMode.heardText, "what about Friday")
    }

    func testTheReplysOwnWordsNeverInterruptIt() async throws {
        _ = try await speaking()
        rig.audio.events.speechStarted()
        rig.hear("one is here")
        await rig.pass(.seconds(1))
        XCTAssertEqual(pocketMode.state, .speaking)
    }

    func testAReplyThatSaysTheWakePhraseDoesNotStopItself() async throws {
        _ = try await speaking("Just say Hey Jarvis to wake me. Then ask. ")
        rig.hear("say hey jarvis to wake")
        await rig.settle()
        XCTAssertEqual(pocketMode.state, .speaking)
        XCTAssertEqual(pocketMode.wakes, 1, "only yours")
        // Your own, once that sentence is over.
        rig.speaker.finishSentence()
        await rig.pass(.milliseconds(1_600))
        rig.hear("say hey jarvis to wake hey jarvis")
        XCTAssertEqual(pocketMode.state, .capturing)
        XCTAssertEqual(pocketMode.wakes, 2)
    }

    func testTheWakePhraseInterruptsAReply() async throws {
        let (socket, _) = try await speaking()
        await rig.pass(.seconds(2))
        rig.hear("Hey Jarvis")
        XCTAssertEqual(pocketMode.state, .capturing)
        let abort = try await socket.nextRequest()
        XCTAssertEqual(abort.method, "chat.abort")
    }

    // MARK: Stop words (D21)

    func testStopWhileSpeakingStopsAndSendsNothing() async throws {
        let (socket, run) = try await speaking()
        await rig.pass(.seconds(2))
        await rig.say("Hey Jarvis, stop")
        XCTAssertEqual(pocketMode.state, .armed)
        let abort = try await socket.nextRequest()
        XCTAssertEqual(abort.method, "chat.abort")
        XCTAssertEqual(abort.params["runId"]?.string, run)
        XCTAssertEqual(rig.questions, ["tell me a story"])
    }

    func testStopWhileThinkingStopsTheRun() async throws {
        let socket = try await rig.armed()
        let run = try await rig.ask("Hey Jarvis, do something slow", on: socket)
        await rig.pass(.seconds(2))
        await rig.say("Hey Jarvis, please stop")
        let abort = try await socket.nextRequest()
        XCTAssertEqual(abort.method, "chat.abort")
        XCTAssertEqual(abort.params["runId"]?.string, run)
        XCTAssertEqual(pocketMode.state, .armed)
        XCTAssertEqual(rig.questions.count, 1)
    }

    /// The wake phrase isn't needed for it (decision 134).
    func testStopOnItsOwnWhileThinkingStopsTheRun() async throws {
        let socket = try await rig.armed()
        let run = try await rig.ask("Hey Jarvis, do something slow", on: socket)
        await rig.pass(.seconds(2))
        await rig.say("Stop.")
        XCTAssertEqual(pocketMode.state, .armed)
        let abort = try await socket.nextRequest()
        XCTAssertEqual(abort.method, "chat.abort")
        XCTAssertEqual(abort.params["runId"]?.string, run)
        XCTAssertEqual(rig.audio.played.last, .armed, "you hear that it worked")
        XCTAssertEqual(rig.questions.count, 1)
    }

    func testStopOnItsOwnDropsARequestThatWaitsForTheConnection() async throws {
        let socket = try await rig.armed()
        socket.drop()
        await rig.eventually("the loss") { !pocketMode.machine.isConnected }
        await rig.say("Hey Jarvis, what time is it?")
        XCTAssertEqual(pocketMode.state, .thinking(unsent: "what time is it?"))
        await rig.pass(.milliseconds(500))
        await rig.say("Stop")
        XCTAssertEqual(pocketMode.state, .armed)
        XCTAssertEqual(rig.questions, [])
    }

    func testOtherWordsWhileThinkingStopNothing() async throws {
        let socket = try await rig.armed()
        _ = try await rig.ask("Hey Jarvis, do something slow", on: socket)
        await rig.pass(.seconds(2))
        await rig.say("Stop the timer on MoonShot")
        XCTAssertEqual(pocketMode.state, .thinking(unsent: nil))
        await rig.pass(.seconds(3))
        // The recognizer can be behind: at first it has only the first word.
        rig.audio.events.speechStarted()
        await rig.pass(.milliseconds(500))
        rig.hear("Stop")
        await rig.pass(.milliseconds(300))
        rig.audio.events.speechEnded()
        await rig.pass(.milliseconds(200))
        rig.hear("Stop the timer", final: true)
        await rig.pass(.seconds(1))
        XCTAssertEqual(pocketMode.state, .thinking(unsent: nil))
    }

    func testDiagnosticsShowsWhatHappensToOtherAudio() async throws {
        _ = try await rig.armed()
        let lines = pocketMode.diagnosticLines
        XCTAssertTrue(lines.contains("Other apps' audio: advanced ducking on, minimum level"), "\(lines)")
    }

    func testStopAloneWhileArmedDoesNothing() async throws {
        _ = try await rig.armed()
        await rig.say("Stop")
        XCTAssertEqual(pocketMode.state, .armed)
        XCTAssertEqual(rig.questions, [])
        XCTAssertEqual(rig.audio.played, [.armed])
    }

    // MARK: Starting and failing

    func testUnpairedItPlaysItsSoundAndDoesNotListen() async throws {
        pocketMode.start()
        await rig.settle()
        XCTAssertEqual(pocketMode.state, .off)
        XCTAssertFalse(pocketMode.isRunning)
        XCTAssertEqual(rig.audio.played, [.pairingNeeded])
        XCTAssertNotNil(pocketMode.problem)
        XCTAssertFalse(rig.recognizer.isRunning)
    }

    func testWithNoOnDeviceRecognizerItSaysSoAndDoesNotListen() async throws {
        _ = try await rig.gateway.connected()
        rig.recognizer.error = RecognizerError.notOnDevice
        pocketMode.start()
        await rig.eventually("the problem") { pocketMode.problem != nil }
        XCTAssertEqual(pocketMode.problem, RecognizerError.notOnDevice.localizedDescription)
        XCTAssertFalse(pocketMode.isRunning)
        XCTAssertFalse(rig.audio.isRunning)
        XCTAssertFalse(rig.gateway.service.isVoiceSessionActive)
    }

    func testAMissingPermissionIsSaid() async throws {
        _ = try await rig.gateway.connected()
        rig.permissionProblem = "Allow the microphone."
        pocketMode.start()
        await rig.eventually("the problem") { pocketMode.problem == "Allow the microphone." }
        XCTAssertFalse(pocketMode.isRunning)
    }

    func testStopLetsEverythingGo() async throws {
        _ = try await rig.armed()
        pocketMode.stop(.button)
        XCTAssertEqual(pocketMode.state, .off)
        XCTAssertFalse(rig.audio.isRunning)
        XCTAssertFalse(rig.recognizer.isRunning)
        XCTAssertFalse(rig.gateway.service.isVoiceSessionActive)
    }

    func testStartTappedTwiceStillStarts() async throws {
        _ = try await rig.gateway.connected()
        rig.audio.isSlow = true
        pocketMode.start()
        await rig.eventually("the engine starting") { rig.audio.isStarting }
        pocketMode.start()
        rig.audio.letStart()
        await rig.eventually("armed") { pocketMode.state == .armed }
        XCTAssertTrue(rig.audio.isRunning)
    }

    func testStopWhileTheEngineStartsWins() async throws {
        _ = try await rig.gateway.connected()
        rig.audio.isSlow = true
        pocketMode.start()
        await rig.eventually("the engine starting") { rig.audio.isStarting }
        pocketMode.stop(.button)
        XCTAssertFalse(pocketMode.isRunning)
        rig.audio.letStart()
        await rig.settle()
        XCTAssertEqual(pocketMode.state, .off)
        XCTAssertFalse(rig.audio.isRunning)
        XCTAssertNil(pocketMode.problem)
        XCTAssertFalse(rig.gateway.service.isVoiceSessionActive)
    }

    func testEveryStopSaysWhy() async throws {
        _ = try await rig.armed()
        rig.audio.events.failed()
        XCTAssertEqual(pocketMode.state, .off)
        XCTAssertEqual(rig.audio.played.last, .stopped)
        OCLog.store.flush()
        XCTAssertTrue(OCLog.store.logText().contains("Listening stopped: the microphone didn't come back"))
    }

    func testAMicrophoneThatStaysAwayIsNeverSilent() async throws {
        _ = try await rig.armed()
        rig.audio.events.interruptionBegan()
        XCTAssertFalse(rig.audio.isRunning)
        rig.audio.error = VoiceAudioError.noMicrophone
        rig.audio.events.interruptionEnded()
        await rig.eventually("off") { pocketMode.state == .off }
        XCTAssertEqual(rig.audio.played.last, .stopped)
        XCTAssertNotNil(pocketMode.problem)
    }

    func testARequestWaitsForTheConnection() async throws {
        let socket = try await rig.armed()
        socket.drop()
        await rig.eventually("the loss") { !pocketMode.machine.isConnected }
        await rig.say("Hey Jarvis, are you there")
        XCTAssertEqual(pocketMode.state, .thinking(unsent: "are you there"))
        XCTAssertEqual(rig.questions, [])
    }

    // MARK: SFSpeechRecognizer's tasks (decision 114)

    /// One phrase of `task`, from `start` to now.
    private func hear(_ text: String, task: Int, from start: Duration, final: Bool = false) {
        rig.recognizer.onPiece?(.init(
            text: text, start: start, end: rig.now, isFinal: final, task: task, canStartOver: true
        ))
    }

    func testFiveWakesInARowWithTasksThatOverlap() async throws {
        rig.recognizer.hasTasks = true
        let socket = try await rig.armed()
        for turn in 1...5 {
            await rig.pass(.seconds(3))
            let first = rig.recognizer.task
            let start = rig.now
            rig.audio.events.speechStarted()
            await rig.pass(.milliseconds(500))
            hear("Hey Jarvis", task: first, from: start)
            XCTAssertEqual(pocketMode.wakes, turn)
            await rig.pass(.milliseconds(500))
            hear("Hey Jarvis what time is it", task: first, from: start)
            rig.audio.events.speechEnded()
            XCTAssertEqual(rig.recognizer.task, first + 1, "handed over")
            await rig.pass(.milliseconds(1_200))
            let request = try await socket.nextRequest()
            XCTAssertEqual(request.params["message"]?.string, "[voice] what time is it", "turn \(turn)")
            rig.gateway.accept(request, on: socket)
            // The old task's final comes after the request was sent.
            hear("Hey Jarvis, what time is it?", task: first, from: start, final: true)
            let run = request.params["idempotencyKey"]?.string ?? ""
            final("It's nine.", run: run, seq: turn, on: socket)
            await rig.eventually("the reply") { pocketMode.state == .speaking }
            rig.speaker.finishAll()
            await rig.eventually("follow-up") { pocketMode.state == .followUp }
            await rig.pass(.milliseconds(6_100))
            XCTAssertEqual(pocketMode.state, .armed)
        }
    }

    // MARK: The wake phrase again, and words taken back

    /// Build 9.1, 12:59:25: 25 s of speech ended as "Nothing was said after the wake phrase".
    func testTheWakePhraseAtTheEndOfARequestKeepsIt() async throws {
        let socket = try await rig.armed()
        await rig.pass(.milliseconds(500))
        rig.audio.events.speechStarted()
        rig.hear("Hey Jarvis plan a trip to Kerala")
        await rig.pass(.seconds(3))
        rig.hear("Hey Jarvis plan a trip to Kerala hey Jarvis")
        await rig.pass(.milliseconds(300))
        rig.audio.events.speechEnded()
        rig.hear("Hey Jarvis, plan a trip to Kerala, hey Jarvis.", final: true)
        await rig.pass(.milliseconds(1_200))
        try await assertSent("plan a trip to Kerala,", on: socket)
    }

    func testTheWakePhraseInAFollowUpKeepsWhatCameBefore() async throws {
        let (socket, run) = try await speaking()
        final("One is here. Two is next.", run: run, seq: 2, on: socket)
        await rig.settle()
        rig.speaker.finishAll()
        await rig.eventually("follow-up") { pocketMode.state == .followUp }
        await rig.pass(.seconds(2))
        rig.audio.events.speechStarted()
        await rig.pass(.milliseconds(500))
        rig.hear("And tomorrow hey Jarvis in Pune")
        rig.audio.events.speechEnded()
        rig.hear("And tomorrow, hey Jarvis, in Pune?", final: true)
        await rig.pass(.milliseconds(1_200))
        try await assertSent("And tomorrow, in Pune?", on: socket)
    }

    func testARequestTheRecognizerTakesBackIsStillSent() async throws {
        let socket = try await rig.armed()
        await rig.pass(.milliseconds(500))
        rig.audio.events.speechStarted()
        rig.hear("Hey Jarvis turn on the lights")
        await rig.pass(.milliseconds(500))
        rig.hear("Hey Jarvis")
        rig.audio.events.speechEnded()
        await rig.pass(.seconds(5))
        XCTAssertEqual(pocketMode.state, .capturing, "it waits for words first")
        await rig.pass(.seconds(2))
        try await assertSent("turn on the lights", on: socket)
    }

    func testARequestIsNeverSentEmpty() async throws {
        _ = try await rig.armed()
        await rig.pass(.milliseconds(500))
        rig.audio.events.speechStarted()
        rig.hear("Hey Jarvis what")
        await rig.pass(.milliseconds(500))
        // The recognizer takes the word back.
        rig.hear("Hey Jarvis")
        rig.audio.events.speechEnded()
        await rig.pass(.seconds(5))
        XCTAssertEqual(pocketMode.state, .capturing, "it waits for words")
        await rig.pass(.seconds(2))
        XCTAssertEqual(pocketMode.state, .armed)
        XCTAssertEqual(rig.questions, [])
    }

    func testARecognizerThatHearsNothingIsReported() async throws {
        _ = try await rig.armed()
        for _ in 0..<4 {
            rig.audio.events.speechStarted()
            await rig.pass(.milliseconds(300))
            rig.audio.events.speechEnded()
        }
        XCTAssertEqual(rig.recognizer.unheard, 1)
    }

    func testAnotherRecognizerTakesOverOnlyWhenArmedAndQuiet() async throws {
        _ = try await rig.armed()
        XCTAssertTrue(rig.recognizer.isQuiet())
        rig.audio.events.speechStarted()
        XCTAssertFalse(rig.recognizer.isQuiet())
        rig.audio.events.speechEnded()
        await rig.pass(.milliseconds(500))
        rig.hear("Hey Jarvis")
        XCTAssertFalse(rig.recognizer.isQuiet(), "capturing")
        rig.recognizer.onChange?(.init(engine: .dictationTranscriber, locale: "en_IN"))
        XCTAssertEqual(pocketMode.recognizerName, "DictationTranscriber en-IN")
        XCTAssertEqual(pocketMode.state, .capturing)
    }

    // MARK: First words (decision 115)

    /// In Follow-up, with nothing said yet.
    private func followUp() async throws -> ScriptedSocket {
        let (socket, run) = try await speaking()
        final("One is here. Two is next.", run: run, seq: 2, on: socket)
        await rig.eventually("the end") { rig.answers.count == 1 }
        await rig.pass(.seconds(2))
        rig.speaker.finishAll()
        XCTAssertEqual(pocketMode.state, .followUp)
        return socket
    }

    private func assertSent(_ request: String, on socket: ScriptedSocket) async throws {
        let sent = try await socket.nextRequest()
        XCTAssertEqual(sent.params["message"]?.string, "[voice] " + request)
    }

    func testAFollowUpKeepsWordsHeardBeforeSilero() async throws {
        let socket = try await followUp()
        await rig.pass(.milliseconds(1_600))
        rig.hear("And what about")
        rig.audio.events.speechStarted()
        await rig.pass(.milliseconds(500))
        rig.hear("And what about Friday")
        rig.audio.events.speechEnded()
        rig.hear("And what about Friday?", final: true)
        await rig.pass(.milliseconds(1_200))
        try await assertSent("And what about Friday?", on: socket)
    }

    func testAFollowUpBegunAsTheReplyEndsKeepsItsFirstWords() async throws {
        let (socket, run) = try await speaking()
        final("One is here. Two is next.", run: run, seq: 2, on: socket)
        await rig.eventually("the end") { rig.answers.count == 1 }
        await rig.pass(.seconds(2))
        rig.audio.events.speechStarted()
        await rig.pass(.milliseconds(200))
        rig.hear("What about")
        XCTAssertEqual(pocketMode.state, .speaking, "not yet 600 ms")
        rig.speaker.finishAll()
        await rig.pass(.milliseconds(300))
        rig.hear("What about Friday")
        rig.audio.events.speechEnded()
        rig.hear("What about Friday?", final: true)
        await rig.pass(.milliseconds(1_200))
        try await assertSent("What about Friday?", on: socket)
    }

    func testAnInterruptionKeepsWordsHeardBeforeSilero() async throws {
        let (socket, _) = try await speaking()
        await rig.pass(.seconds(2))
        rig.hear("Tell me")
        await rig.pass(.milliseconds(200))
        XCTAssertEqual(pocketMode.state, .speaking)
        rig.audio.events.speechStarted()
        await rig.pass(.milliseconds(500))
        XCTAssertEqual(pocketMode.state, .capturing)
        rig.hear("Tell me about Friday")
        rig.audio.events.speechEnded()
        rig.hear("Tell me about Friday.", final: true)
        let abort = try await socket.nextRequest()
        XCTAssertEqual(abort.method, "chat.abort")
        await rig.pass(.milliseconds(1_200))
        try await assertSent("Tell me about Friday.", on: socket)
    }

    /// Build 8.5, 14:00:37: only "to Kerala." arrived.
    func testAPauseWhileYouInterruptKeepsWhatCameBefore() async throws {
        let (socket, _) = try await speaking()
        await rig.pass(.seconds(4))
        rig.audio.events.speechStarted()
        await rig.pass(.milliseconds(300))
        rig.hear("Give me an itinerary")
        await rig.pass(.milliseconds(50))
        rig.audio.events.speechEnded()
        XCTAssertEqual(pocketMode.state, .speaking, "not yet 600 ms")
        await rig.pass(.milliseconds(1_250))
        rig.audio.events.speechStarted()
        await rig.pass(.milliseconds(500))
        XCTAssertEqual(pocketMode.state, .capturing)
        rig.hear("Give me an itinerary for a short trip to Kerala")
        rig.audio.events.speechEnded()
        rig.hear("Give me an itinerary for a short trip to Kerala.", final: true)
        _ = try await socket.nextRequest()
        await rig.pass(.milliseconds(1_200))
        try await assertSent("Give me an itinerary for a short trip to Kerala.", on: socket)
    }

    func testWordsTheReplyAlsoSaidAreKeptWhenItSaidThemEarlier() async throws {
        let (socket, _) = try await speaking("Here is an itinerary for a short trip to Goa, by train. Next. ")
        await rig.pass(.seconds(7))
        rig.hear("An itinerary for")
        rig.audio.events.speechStarted()
        await rig.pass(.milliseconds(500))
        rig.hear("An itinerary for a short trip to Kerala")
        XCTAssertEqual(pocketMode.state, .capturing)
        rig.audio.events.speechEnded()
        rig.hear("An itinerary for a short trip to Kerala.", final: true)
        _ = try await socket.nextRequest()
        await rig.pass(.milliseconds(1_200))
        try await assertSent("An itinerary for a short trip to Kerala.", on: socket)
    }

    /// The microphone picks up the reply, and then you speak.
    func testOnlyWordsThatWerePlayingAreLeftOutOfAnInterruption() async throws {
        let sentence = "Here is an itinerary for a short trip."
        let (socket, _) = try await speaking(sentence + " Next. ")
        // The synthesizer's marks: a word each half second. "a" is played at 2.5 s, "short" at 3 s.
        var marks: [SpeechTimeline.Mark] = []
        var place = 0
        for word in sentence.split(separator: " ") {
            marks.append(.init(location: place, length: word.count, start: .milliseconds(500 * marks.count)))
            place += word.count + 1
        }
        rig.speaker.onProgress?(SpeechTimeline(sentence: sentence, marks: marks, length: .seconds(4)), .zero)
        await rig.pass(.milliseconds(3_200))
        rig.audio.events.speechStarted()
        rig.hear("a short")
        await rig.pass(.milliseconds(600))
        XCTAssertEqual(pocketMode.state, .speaking, "only the reply so far")
        rig.hear("a short give me a short trip to Kerala")
        XCTAssertEqual(pocketMode.state, .capturing)
        rig.audio.events.speechEnded()
        rig.hear("a short give me a short trip to Kerala.", final: true)
        _ = try await socket.nextRequest()
        await rig.pass(.milliseconds(1_200))
        try await assertSent("give me a short trip to Kerala.", on: socket)
    }

    func testAnInterruptionBegunWhileItWasThinkingKeepsItsFirstWords() async throws {
        let socket = try await rig.armed()
        let run = try await rig.ask("Hey Jarvis, tell me a story", on: socket)
        await rig.pass(.seconds(3))
        rig.audio.events.speechStarted()
        await rig.pass(.milliseconds(300))
        rig.hear("Never mind the story")
        delta("One is here. Two is next. ", run: run, seq: 1, on: socket)
        await rig.eventually("speaking") { pocketMode.state == .speaking }
        await rig.pass(.milliseconds(500))
        XCTAssertEqual(pocketMode.state, .capturing)
        rig.hear("Never mind the story tell me the news")
        XCTAssertEqual(pocketMode.heardText, "Never mind the story tell me the news")
    }

    // MARK: Only punctuation

    func testStopWhoseFinalResultIsOnlyAFullStopStops() async throws {
        _ = try await rig.armed()
        await rig.say("Hey Jarvis")
        XCTAssertEqual(pocketMode.state, .capturing)
        rig.audio.events.speechStarted()
        await rig.pass(.milliseconds(300))
        rig.hear("Stop")
        rig.audio.events.speechEnded()
        rig.hear(".", final: true)
        XCTAssertEqual(pocketMode.heardText, "Stop")
        await rig.pass(.milliseconds(1_500))
        XCTAssertEqual(pocketMode.state, .armed)
        XCTAssertEqual(rig.questions, [])
    }

    func testPunctuationAloneIsNeverSent() async throws {
        _ = try await rig.armed()
        await rig.say("Hey Jarvis")
        rig.audio.events.speechStarted()
        rig.hear("...", final: true)
        rig.audio.events.speechEnded()
        await rig.pass(.seconds(3))
        XCTAssertEqual(pocketMode.state, .capturing, "it waits for words")
        await rig.pass(.seconds(5))
        XCTAssertEqual(pocketMode.state, .armed)
        XCTAssertEqual(rig.questions, [])
    }

    // MARK: Diagnostics

    func testDiagnosticsCompareRecognizersAndHoldNoWords() async throws {
        rig.settings.recognizer = .dictation
        _ = try await speaking()
        let text = pocketMode.diagnosticLines.joined(separator: "\n")
        XCTAssertTrue(text.contains("Median to first audio, DictationTranscriber en-IN"), text)
        XCTAssertTrue(text.contains("Last recognizer results: t0 6w (armed)"), text)
        OCLog.store.flush()
        for words in ["tell me a story", "One is here", "Jarvis", "MoonShot", "Test glasses"] {
            XCTAssertFalse(text.contains(words), words)
            XCTAssertFalse(OCLog.store.logText().contains(words), words)
        }
    }
}
