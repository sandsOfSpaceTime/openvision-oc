// OpenVision OC - ChatStreamReducer.swift
// Turns one session's chat events into the reply's text for speech (docs/fork/PLAN.md sections 6
// and 12). Pure: no I/O and no clock, so every rule is a unit test.
// Ported from OpenClawKit's GatewayLiveTextProjection.swift and the gateway client's
// chat-stream-message.ts and chat-stream-projection.ts (OpenClaw 2026.11.3, MIT; see
// THIRD_PARTY_NOTICES.md).

/// Follows one session's replies and reports each run's whole text so far.
///
/// - A delta's `message` snapshot is the whole text so far, its own delta included, so it
///   replaces the text instead of adding to it.
/// - Without a snapshot, `replace: true` replaces the text and any other delta appends. An empty
///   append changes nothing.
/// - An append to a run with no text yet has nothing to attach to: the reducer asks for a
///   baseline, which comes from `chat.history`'s `inFlightRun` through `adopt`.
/// - Live text wins: `adopt` only fills a missing baseline. Once a live frame has set a run's
///   text, a later `adopt` is ignored, because `inFlightRun.text` can run ahead of the deltas a
///   socket has been sent, and adopting it would double the text they then add
///   (docs/fork/DECISIONS.md 46).
/// - `final`, `aborted` and `error` end a run, and its later events are ignored. An end whose
///   message shows no text takes the message's content when that carries on from the run's last
///   text that wasn't empty: the gateway empties a live final's display list once it has published
///   the message, and the deltas a socket was sent can stop short of the content
///   (docs/fork/DECISIONS.md 98). Otherwise it keeps that last text, even after the empty `replace`
///   the gateway sends before a final, so a final never erases text that streamed
///   (docs/fork/DECISIONS.md 93). Live retractions still pass through while the run streams.
/// - A new run id takes over, and the run it replaces is ignored from then on.
/// - Events for other sessions, `status` events and unknown states are ignored. The run's own
///   `seq` isn't used: one socket delivers a run's events in order, and `GatewayClient` checks the
///   frame `seq` for gaps.
public struct ChatStreamReducer: Sendable {
    public enum Input: Sendable, Equatable {
        case event(ChatEvent)
        /// `chat.history`'s `inFlightRun`, after a reconnect or when asked for a baseline.
        case adopt(ChatInFlightRun)
        /// A new socket. Frames may have been missed, so the next append asks for a baseline.
        case reset
        /// The run ended where this reducer couldn't see it, and its reply came from
        /// `chat.history`: its later events are ignored.
        case finished(runId: String)
    }

    public enum Outcome: Sendable, Equatable {
        case final
        case aborted
        case error(message: String?)
    }

    public enum Output: Sendable, Equatable {
        /// The run's whole text so far.
        case text(runId: String, fullText: String)
        /// The run ended, with its last text.
        case ended(runId: String, outcome: Outcome, text: String)
        /// An append arrived for a run whose text isn't known: fetch `chat.history` and `adopt`.
        case needsBaseline(runId: String)
    }

    private struct Run: Sendable {
        let id: String
        /// nil until a snapshot, a replace or an adopted run gives the text.
        var text: String?
        /// The last text that wasn't empty, for an end that carries none.
        var lastText: String?
    }

    public let sessionKey: String
    private let endedRunLimit: Int
    private var current: Run?
    /// Ended and superseded runs, oldest first, at most `endedRunLimit`.
    private var endedRuns: [String] = []

    /// - Parameter endedRunLimit: how many ended runs to remember, so their late events are ignored.
    public init(sessionKey: String, endedRunLimit: Int = 64) {
        self.sessionKey = sessionKey
        self.endedRunLimit = max(endedRunLimit, 1)
    }

    /// The run being followed, if any.
    public var currentRunId: String? {
        current?.id
    }

    /// True when `runId` ended or was superseded, so its later events are ignored.
    public func hasEnded(_ runId: String) -> Bool {
        endedRuns.contains(runId)
    }

    /// The last text that wasn't empty of `runId`, while it's the run being followed.
    public func streamedText(of runId: String) -> String? {
        current?.id == runId ? current?.lastText : nil
    }

    /// Applies `input` and returns what changed, if anything.
    public mutating func reduce(_ input: Input) -> Output? {
        switch input {
        case .reset:
            current = nil
            return nil
        case let .adopt(run):
            guard !endedRuns.contains(run.runId) else { return nil }
            // Live text wins: fill only a missing baseline, for no run yet or for this run.
            if let current, current.id != run.runId || current.text != nil {
                return nil
            }
            return setText(run.text, runId: run.runId)
        case let .finished(runId):
            if current?.id == runId {
                current = nil
            }
            remember(runId)
            return nil
        case let .event(event):
            guard event.sessionKey == sessionKey, !endedRuns.contains(event.runId) else { return nil }
            return apply(event)
        }
    }

    private mutating func apply(_ event: ChatEvent) -> Output? {
        switch event.kind {
        case .status, .unknown:
            return nil
        case let .delta(text, replace, snapshot):
            if let snapshot {
                return setText(snapshot.text, runId: event.runId)
            }
            if replace {
                return setText(text, runId: event.runId)
            }
            return append(text, runId: event.runId)
        case let .final(message):
            return end(event.runId, outcome: .final, message: message)
        case let .aborted(message):
            return end(event.runId, outcome: .aborted, message: message)
        case let .error(errorMessage):
            return end(event.runId, outcome: .error(message: errorMessage), message: nil)
        }
    }

    private mutating func append(_ text: String, runId: String) -> Output? {
        takeOver(runId)
        guard let previous = current?.text else { return .needsBaseline(runId: runId) }
        guard !text.isEmpty else { return nil }
        return setText(previous + text, runId: runId)
    }

    private mutating func setText(_ text: String, runId: String) -> Output? {
        takeOver(runId)
        guard current?.text != text else { return nil }
        let lastText = text.isEmpty ? current?.lastText : text
        current = Run(id: runId, text: text, lastText: lastText)
        return .text(runId: runId, fullText: text)
    }

    private mutating func end(_ runId: String, outcome: Outcome, message: ChatMessage?) -> Output {
        takeOver(runId)
        let text = Self.endText(of: message, streamed: current?.lastText)
        current = nil
        remember(runId)
        return .ended(runId: runId, outcome: outcome, text: text)
    }

    /// The text a run ends with: its message's text when it has some; else the message's content
    /// when that carries on from what streamed; else what streamed.
    static func endText(of message: ChatMessage?, streamed: String?) -> String {
        if let text = message?.text, !text.isEmpty {
            return text
        }
        let streamed = streamed ?? ""
        if let content = message?.contentText, !content.isEmpty, content.continues(streamed) {
            return content
        }
        return streamed
    }

    /// Makes `runId` the current run. The run it replaces is ignored from then on.
    private mutating func takeOver(_ runId: String) {
        guard current?.id != runId else { return }
        if let previous = current {
            remember(previous.id)
        }
        current = Run(id: runId, text: nil)
    }

    private mutating func remember(_ runId: String) {
        guard !endedRuns.contains(runId) else { return }
        endedRuns.append(runId)
        if endedRuns.count > endedRunLimit {
            endedRuns.removeFirst(endedRuns.count - endedRunLimit)
        }
    }
}

extension String {
    /// True when this text starts with `start`, white space at the ends of either aside: the same
    /// reply, or a longer copy of one that was cut short.
    func continues(_ start: String) -> Bool {
        trimmedOfWhiteSpace.hasPrefix(start.trimmedOfWhiteSpace)
    }

    private var trimmedOfWhiteSpace: Substring {
        let start = firstIndex { !$0.isWhitespace } ?? endIndex
        let end = lastIndex { !$0.isWhitespace }.map { index(after: $0) } ?? start
        return self[start..<end]
    }
}
