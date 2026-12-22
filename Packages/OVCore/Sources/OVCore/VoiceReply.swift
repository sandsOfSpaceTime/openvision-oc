// OpenVision OC - VoiceReply.swift
// One voice request's reply, as sentences to speak (docs/fork/PLAN.md section 7; docs/fork/DECISIONS.md
// 46, 53, 92, 93 and 98). It takes what GatewayClient reports of the run. Text that streams is spoken
// sentence by sentence. A message the agent sent with the message tool is spoken too, once: the
// gateway also sends every normal reply's own message just before its final, so messages wait for the
// run to end, and one that repeats the reply is dropped.

import Foundation

public struct VoiceReply: Sendable {
    public enum Ending: Sendable, Equatable {
        /// Nothing more to speak after this.
        case finished
        /// The run failed: a short message to speak, if there is one.
        case failed(message: String?)
    }

    /// What one report adds.
    public struct Step: Sendable, Equatable {
        public var sentences: [String]
        public var ending: Ending?

        public init(sentences: [String] = [], ending: Ending? = nil) {
            self.sentences = sentences
            self.ending = ending
        }
    }

    public static let unanswered = "Your agent ended without a reply."
    /// Spoken for an answer that is only code or links.
    public static let nothingToRead = "There's nothing in that answer to read out. It's in History."
    static let unexplainedFailure = "Something went wrong with that request."
    /// A spoken failure is cut there.
    static let failureLimit = 160
    /// Two texts with this many characters the same at the start are copies of one another.
    static let sameStart = 200

    /// The reply as text, for the screen and History.
    public private(set) var text = ""
    /// True once `apply` returned an ending.
    public private(set) var isFinished = false

    private var splitter = SpeechSplitter()
    private var held: [ChatSessionMessage] = []
    private var hasSpoken = false
    /// The run ended with no text: its message is still to come.
    private var awaitsMessage = false

    public init() {}

    public mutating func apply(_ reply: GatewayClient.Reply) -> Step {
        guard !isFinished else { return Step() }
        var step: Step
        switch reply {
        case let .text(_, fullText):
            // The gateway clears the live text just before every final.
            if !fullText.isEmpty {
                text = fullText
            }
            step = Step(sentences: splitter.update(fullText, isFinal: false))
        case let .ended(_, outcome, finalText, _):
            step = end(outcome, finalText)
        case let .sessionMessage(message):
            step = take(message)
        case .unanswered:
            step = Step(ending: .failed(message: Self.unanswered))
        }
        if !step.sentences.isEmpty {
            hasSpoken = true
        }
        if step.ending != nil {
            isFinished = true
        }
        return step
    }

    /// A gateway error as one short sentence.
    public static func spokenFailure(_ message: String?) -> String {
        var splitter = SpeechSplitter()
        guard let sentence = message.flatMap({ splitter.update($0, isFinal: true).first }) else {
            return unexplainedFailure
        }
        return sentence.count > failureLimit ? unexplainedFailure : sentence
    }

    private mutating func take(_ message: ChatSessionMessage) -> Step {
        guard !StopCommand.isAbortNotice(message.text), !message.text.trimmingEdges().isEmpty else { return Step() }
        held.append(message)
        return awaitsMessage ? finish("") : Step()
    }

    private mutating func end(_ outcome: ChatStreamReducer.Outcome, _ finalText: String) -> Step {
        if StopCommand.isAbortNotice(finalText) {
            return Step(ending: .finished)
        }
        switch outcome {
        case .final:
            if finalText.isEmpty, held.isEmpty {
                awaitsMessage = true
                return Step()
            }
            return finish(finalText)
        case .aborted:
            if !finalText.isEmpty {
                text = finalText
            }
            return Step(ending: .finished)
        case let .error(message):
            return Step(ending: .failed(message: message))
        }
    }

    /// The run ended with `finalText`: speaks the rest of it, and the messages it didn't repeat.
    private mutating func finish(_ finalText: String) -> Step {
        var whole = finalText
        // A held message that starts with the reply and goes on is the whole reply.
        let longer = held.filter { !$0.isIncomplete && $0.text.count > finalText.count && $0.text.continues(finalText) }
        if !finalText.isEmpty, let longest = longer.max(by: { $0.text.count < $1.text.count }) {
            whole = longest.text
        }
        let wasSilent = !hasSpoken
        let rest = splitter.update(whole, isFinal: true)
        var others: [String] = []
        for message in held.map({ $0.text.trimmingEdges() })
        where !whole.contains(message) && !others.contains(message) && !isCutCopy(message, of: whole) {
            others.append(message)
        }
        held = []
        let spoken = others.flatMap { message in
            var splitter = SpeechSplitter()
            return splitter.update(message, isFinal: true)
        }
        // Messages came before a reply that hadn't started, and after one that had.
        var sentences = wasSilent ? spoken + rest : rest + spoken
        let texts = (wasSilent ? others + [whole] : [whole] + others).filter { !$0.isEmpty }
        text = texts.joined(separator: "\n\n")
        if sentences.isEmpty, wasSilent {
            sentences = [Self.nothingToRead]
        }
        return Step(sentences: sentences, ending: .finished)
    }

    /// A long reply's own message is cut short, with a mark at the cut: it starts as the reply does.
    private func isCutCopy(_ message: String, of whole: String) -> Bool {
        let start = message.prefix(Self.sameStart)
        return start.count == Self.sameStart && whole.contains(start)
    }
}
