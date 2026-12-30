// OpenVision OC - PocketModeController+Turns.swift
// Pocket mode's requests and their replies (docs/fork/PLAN.md section 7): sends what you said through
// GatewayService, speaks the reply's sentences as they come, stops the run when you interrupt, and
// notes how long each stage took. A request about what you see waits for a photo first. Requests and
// finished replies go to History (decision 85).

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
        currentTurn = nil
        replyText = ""
        environment.history.addQuestion(request)
        if PhotoIntent(list: settings.photoPhrases).matches(request) {
            takePhoto(for: request, interrupt: interrupt)
        } else {
            send(request, interrupt: interrupt, photo: nil)
        }
    }

    private func send(_ request: String, interrupt: Bool, photo: FittedPhoto?) {
        let gateway = environment.gateway
        // The tag tells the agent to answer for the ear. Everything the app shows or keeps is `request`.
        let turn = ChatTurn(
            sessionKey: gateway.sessionKey,
            message: SpokenRequest.tagged(request),
            attachments: photo.map { [.jpeg($0.data, width: $0.width, height: $0.height)] },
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

    // MARK: Photos

    /// Says so first, takes the photo, and then sends the request with it (docs/fork/DECISIONS.md 127 to 129).
    /// Without a photo the request isn't sent: an answer that hasn't seen anything would mislead.
    private func takePhoto(for request: String, interrupt: Bool) {
        let asked = now
        environment.speaker.speak("Taking a photo.")
        photoTask = Task {
            do {
                try await announcementHeard()
                let photo = try await environment.camera.takePhoto()
                let requestToJPEG = now - asked
                let fitted = try await FittedPhoto.fit(photo.data, within: environment.gateway.photoLimits)
                try Task.checkCancellation()
                photoTask = nil
                note(PhotoRecord(
                    path: photo.path, isNewSession: photo.isNewSession, requestToJPEG: requestToJPEG,
                    captureToJPEG: photo.captureToJPEG, receivedBytes: photo.data.count,
                    width: fitted.width, height: fitted.height, sentBytes: fitted.data.count
                ))
                send(request, interrupt: interrupt, photo: fitted)
                if settings.savesPhotos { await save(photo.data) }
            } catch {
                guard !Task.isCancelled else { return }
                photoTask = nil
                let problem = GlassesProblem.from(error)
                OCLog.info(.voice, "No photo (\(problem.kind, privacy: .public)): the request isn't sent")
                handle(.photoRefused(message: problem.message, hadRun: interrupt))
            }
        }
    }

    /// The camera's light must not come on before you have heard why. A voice that doesn't end gets 4 s.
    private func announcementHeard() async throws {
        let limit = now + .seconds(4)
        while !environment.speaker.isIdle, now < limit {
            try await environment.clock.sleep(for: .milliseconds(50))
        }
        try Task.checkCancellation()
    }

    /// You stopped it, or asked something else.
    func cancelPhoto() {
        guard let photoTask else { return }
        self.photoTask = nil
        photoTask.cancel()
        environment.speaker.stop()
        OCLog.info(.voice, "The photo was cancelled")
    }

    private func note(_ photo: PhotoRecord) {
        photos = photos.suffix(9) + [photo]
        OCLog.info(.voice, "Photo: \(photo.summary, privacy: .public)")
    }

    private func save(_ photo: Data) async {
        do {
            try await environment.camera.save(photo)
        } catch {
            OCLog.error(.voice, "The photo wasn't saved: \(error: error)")
            problem = error is PhotoLibrary.NotAllowed ? error.localizedDescription : "The photo wasn't saved."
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
        guard let index else {
            receiveBriefing(reply)
            return
        }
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
            guard machine.state == .speaking, !machine.isBriefing else { return }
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
            if environment.speaker.isIdle || machine.state != .speaking || machine.isBriefing {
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
        briefings.lastAnswer = turn.reply.text
        guard turn.hasOwnText, !turn.reply.text.isEmpty else { return }
        environment.history.addReply(turn.reply.text)
    }

    // MARK: The player

    func sentenceStarted(_ sentence: String) {
        echoGuard.started(sentence, at: now)
        guard machine.state == .speaking, !machine.isBriefing, let index = currentIndex,
              turns[index].timings.firstAudio == nil
        else { return }
        turns[index].timings.firstAudio = now
        log(turns[index])
        turns[index].hasLoggedTimings = true
    }

    func speakerIsIdle() {
        echoGuard.ended(at: now)
        if machine.isBriefing, machine.state == .speaking {
            briefingWasHeard()
            return
        }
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
