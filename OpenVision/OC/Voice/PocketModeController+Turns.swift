// OpenVision OC - PocketModeController+Turns.swift
// Pocket mode's requests and their replies (docs/fork/PLAN.md section 7): sends what you said through
// GatewayService, speaks the reply's sentences as they come, stops the run when you interrupt, and
// notes how long each stage took. Requests and finished replies go to History (decision 85).

import Foundation
import OVCore

/// One request and its reply.
struct VoiceTurn {
    /// The turn's idempotency key, which the gateway uses as its run id.
    let id: String
    /// Any other id the gateway gave the run.
    var runId: String
    var reply = VoiceReply()
    var timings: TurnTimings
    var hasAnswered = false
    /// True once text came with the run's own id: GatewayChat keeps messages that name no run.
    var hasOwnText = false
    var hasLoggedTimings = false

    func owns(_ run: String) -> Bool {
        run == id || run == runId
    }
}

extension PocketModeController {
    private static let turnLimit = 4

    private var currentIndex: Int? {
        currentTurn.flatMap { id in turns.lastIndex { $0.id == id } }
    }

    // MARK: Sending

    func send(_ request: String, interrupt: Bool) {
        let gateway = environment.gateway
        // The tag tells the agent to answer for the ear. Everything the app shows or keeps is `request`.
        let turn = ChatTurn(
            sessionKey: gateway.sessionKey,
            message: SpokenRequest.tagged(request),
            queueMode: interrupt ? .interrupt : nil
        )
        let id = turn.params.idempotencyKey
        var timings = TurnTimings(recognizer: recognizerName ?? "unknown", endOfSpeech: endOfSpeech)
        timings.sent = now
        turns.append(VoiceTurn(id: id, runId: id, timings: timings))
        if turns.count > Self.turnLimit {
            turns.removeFirst(turns.count - Self.turnLimit)
        }
        currentTurn = id
        replyText = ""
        environment.history.addQuestion(request)
        Task {
            do throws(GatewayClientError) {
                switch try await gateway.send(turn, from: .voice) {
                case .accepted(let ack):
                    accepted(id, runId: ack.runId)
                case .stopped:
                    // The gateway took it as a stop word, and stopped the session's runs.
                    if currentTurn == id {
                        currentTurn = nil
                        handle(.stopCommand)
                    }
                }
            } catch {
                OCLog.error(.voice, "The request wasn't sent: \(error.logName, privacy: .public)")
                guard currentTurn == id else { return }
                currentTurn = nil
                handle(.replyFailed(message: error.spokenMessage))
            }
        }
    }

    private func accepted(_ id: String, runId: String) {
        if let index = turns.lastIndex(where: { $0.id == id }) {
            turns[index].runId = runId
        }
        // Stopped while it was on its way.
        if stoppedTurns.contains(id) {
            Task { await environment.gateway.abort(runId: runId) }
        }
    }

    // MARK: Stopping

    /// Stops the newest request's run, or every run in the session when there's none.
    func abortRun() {
        let index = currentIndex
        currentTurn = nil
        guard let index else {
            Task { await environment.gateway.abort(runId: nil) }
            return
        }
        let turn = turns.remove(at: index)
        stoppedTurns.insert(turn.id)
        // A reply that ended, and was still being spoken, is in History already.
        if !turn.reply.isFinished { keep(turn) }
        log(turn)
        Task { await environment.gateway.abort(runId: turn.runId) }
    }

    // MARK: Replies

    func receive(_ reply: GatewayReply) {
        let index: Int?
        if let run = reply.runId {
            index = turns.lastIndex { $0.owns(run) }
        } else {
            // A session message that names no run belongs to the one going on.
            index = currentIndex
        }
        guard let index else { return }
        let isCurrent = turns[index].id == currentTurn
        if !turns[index].hasAnswered, reply.reply.hasText {
            turns[index].hasAnswered = true
            turns[index].timings.firstDelta = now
        }
        if reply.runId != nil, reply.reply.hasText {
            turns[index].hasOwnText = true
        }
        let step = turns[index].reply.apply(reply.reply)
        if isCurrent {
            replyText = turns[index].reply.text
            speak(step.sentences)
        }
        if let ending = step.ending {
            ended(at: index, ending, isCurrent: isCurrent)
        }
    }

    private func speak(_ sentences: [String]) {
        for sentence in sentences {
            if case .thinking(unsent: nil) = machine.state {
                handle(.firstSentence)
            }
            // Not after Thinking gave up, or while you ask the next question.
            guard machine.state == .speaking else { return }
            environment.speaker.speak(sentence)
        }
    }

    private func ended(at index: Int, _ ending: VoiceReply.Ending, isCurrent: Bool) {
        keep(turns[index])
        guard isCurrent else {
            turns.remove(at: index)
            return
        }
        switch ending {
        case .finished:
            // Follow-up starts once everything was heard.
            if environment.speaker.isIdle || machine.state != .speaking {
                replyWasHeard()
            }
        case .failed(let message):
            log(turns[index])
            turns.remove(at: index)
            currentTurn = nil
            handle(.replyFailed(message: message))
        }
    }

    private func replyWasHeard() {
        if let index = currentIndex {
            log(turns[index])
            turns.remove(at: index)
        }
        currentTurn = nil
        handle(.replyEnded)
    }

    /// Puts the reply in History, unless the chat already did.
    private func keep(_ turn: VoiceTurn) {
        guard turn.hasOwnText, !turn.reply.text.isEmpty else { return }
        environment.history.addReply(turn.reply.text)
    }

    // MARK: The player

    func sentenceStarted(_ sentence: String) {
        echoGuard.started(sentence, at: now)
        guard machine.state == .speaking, let index = currentIndex, turns[index].timings.firstAudio == nil else {
            return
        }
        turns[index].timings.firstAudio = now
        log(turns[index])
        turns[index].hasLoggedTimings = true
    }

    func speakerIsIdle() {
        echoGuard.ended(at: now)
        guard machine.state == .speaking, let index = currentIndex, turns[index].reply.isFinished else { return }
        replyWasHeard()
    }

    private func log(_ turn: VoiceTurn) {
        guard !turn.hasLoggedTimings else { return }
        timings.add(turn.timings)
        OCLog.info(.voice, "Turn: \(turn.timings.summary, privacy: .public)")
    }
}

extension GatewayClient.Reply {
    /// Whether it brings any of the answer.
    fileprivate var hasText: Bool {
        switch self {
        case .text(_, let text), .ended(_, _, let text, _): return !text.isEmpty
        case .sessionMessage: return true
        case .unanswered: return false
        }
    }
}
