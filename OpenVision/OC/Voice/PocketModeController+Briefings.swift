// OpenVision OC - PocketModeController+Briefings.swift
// Speaks what your agent sends without being asked, such as the morning brief (docs/fork/DECISIONS.md 136):
// after its own sound, only through the glasses or another headset, and only while the glasses say that
// they're worn. Until then it waits, and after 10 minutes it is only in Chat and History, where
// GatewayChat puts every message. OVCore's BriefingQueue decides when; texts never reach the log.

import Foundation
import OVCore

/// Messages you didn't ask for, since Pocket mode started.
struct Briefings {
    static let setting = "Speak messages you didn't ask for"
    /// How often it looks whether a message can be spoken.
    static let poll = Duration.seconds(1)
    /// The sound first, then the words.
    static let cueLength = Duration.milliseconds(450)

    var queue = BriefingQueue()
    /// The one being spoken.
    var current: BriefingQueue.Message?
    /// What the next one waits for.
    var wait: BriefingQueue.Wait?
    /// The glasses' newest word on whether they're worn.
    var isWorn: Bool?
    /// When the connection was last lost: a message that came after it can't be older.
    var connectionLost: Duration?
    /// Your last answer, which can come again as a message.
    var lastAnswer = ""

    var heard = 0
    var stopped = 0
    var tooLate = 0

    /// For Diagnostics. Nil when none came.
    var summary: String? {
        guard heard + stopped + tooLate + queue.count > 0 || current != nil else { return nil }
        let waiting = wait.map { ", \(queue.count) waiting for \($0.rawValue)" } ?? ""
        return "Messages you didn't ask for: \(heard) heard, \(stopped) stopped, \(tooLate) too late\(waiting)"
    }
}

extension PocketModeController {
    /// A message that belongs to no request of yours.
    func receiveBriefing(_ reply: GatewayReply) {
        // The gateway's own notices, such as "Agent was aborted", name no run.
        guard settings.speaksBriefings, state != .off, reply.origin == nil,
              case .sessionMessage(let message) = reply.reply, message.runId != nil,
              !StopCommand.isAbortNotice(message.text), !briefings.lastAnswer.contains(message.text)
        else { return }
        var arrived = now
        if message.wasMissed {
            // Read back after a reconnect: it is as old as the loss, at most. Before this start nobody knows.
            guard let lost = briefings.connectionLost else {
                OCLog.info(.voice, "A message you didn't ask for came while nothing was connected: only in Chat")
                briefings.tooLate += 1
                return
            }
            arrived = lost
        }
        let pushedOut = briefings.queue.add(.init(text: message.text, arrived: arrived))
        briefings.tooLate += pushedOut
        OCLog.info(.voice, "A message you didn't ask for: \(message.text.count) characters")
        lookAtBriefings()
    }

    /// Speaks the next message, or looks again in a second.
    private func lookAtBriefings() {
        cancel(.briefing)
        let late = briefings.queue.dropLate(at: now)
        if late > 0 {
            briefings.tooLate += late
            OCLog.info(.voice, "\(late) messages you didn't ask for waited too long: only in Chat")
        }
        guard state != .off, !briefings.queue.isEmpty else {
            briefings.wait = nil
            return
        }
        let wait = BriefingQueue.Moment(
            isConnected: machine.isConnected, isArmed: state == .armed, isQuiet: isQuiet,
            isPrivate: environment.audio.isPrivate, isWorn: briefings.isWorn
        ).wait
        if let wait {
            if wait != briefings.wait {
                OCLog.info(.voice, "The message waits for \(wait.rawValue, privacy: .public)")
            }
            briefings.wait = wait
            startTimer(.briefing, Briefings.poll) { $0.lookAtBriefings() }
        } else if let message = briefings.queue.next() {
            briefings.wait = briefings.queue.isEmpty ? nil : .turn
            speak(message)
            if !briefings.queue.isEmpty { startTimer(.briefing, Briefings.poll) { $0.lookAtBriefings() } }
        }
    }

    private func speak(_ message: BriefingQueue.Message) {
        var splitter = SpeechSplitter()
        let sentences = splitter.update(message.text, isFinal: true)
        guard !sentences.isEmpty else {
            OCLog.info(.voice, "Nothing to read out in the message")
            return
        }
        let age = Int((now - message.arrived) / .seconds(1))
        OCLog.info(.voice, "Speaks the message, \(age) s after it came")
        briefings.current = message
        heardText = ""
        replyText = message.text
        handle(.briefing)
        startTimer(.briefingVoice, Briefings.cueLength) { controller in
            for sentence in sentences { controller.environment.speaker.speak(sentence) }
        }
    }

    /// All of it was heard.
    func briefingWasHeard() {
        briefings.heard += 1
        briefings.current = nil
        handle(.briefingEnded)
    }

    /// With each new state. One that a pause cuts is spoken again after it; one that you stopped, or talked
    /// over, isn't.
    func noteBriefing(_ state: PocketMode.State) {
        if state == .off {
            // Chat has them.
            briefings.queue = BriefingQueue()
            briefings.wait = nil
        }
        guard state != .speaking, let message = briefings.current else { return }
        briefings.current = nil
        cancel(.briefingVoice)
        if case .paused = state {
            keepForLater(message)
        } else {
            briefings.stopped += 1
        }
    }

    /// Others could hear it now, so it stops at once, and comes again when they can't.
    func hushBriefing(_ why: String) {
        guard machine.isBriefing, state == .speaking, let message = briefings.current else { return }
        OCLog.info(.voice, "The message stops: \(why, privacy: .public)")
        briefings.current = nil
        cancel(.briefingVoice)
        handle(.stopCommand)
        keepForLater(message)
    }

    private func keepForLater(_ message: BriefingQueue.Message) {
        briefings.queue.putBack(message)
        startTimer(.briefing, Briefings.poll) { $0.lookAtBriefings() }
    }
}
