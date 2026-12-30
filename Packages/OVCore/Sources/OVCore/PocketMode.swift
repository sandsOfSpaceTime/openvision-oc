// OpenVision OC - PocketMode.swift
// Pocket mode's voice loop as a pure state machine (docs/fork/PLAN.md section 7;
// docs/fork/DECISIONS.md 56): each event moves it between Off, Armed, Capturing, Thinking,
// Speaking, Follow-up and paused, and returns the actions the app must take. No clock and no I/O:
// timers are actions, and the app sends `timeout` when one fires.

/// Pocket mode's states, events and the actions each transition asks for.
///
/// The app speaks a reply's sentences only in Speaking. `replyEnded` and `replyFailed` always
/// refer to the latest request the app sent; the chat-stream reducer ignores older runs.
public struct PocketMode: Sendable, Equatable {
    public struct Settings: Sendable, Equatable {
        /// With no sentence by then, Thinking plays the "still working" cue and keeps waiting.
        public var stillWorkingAfter: Duration
        /// With no sentence by then, Thinking goes back to Armed without aborting the run.
        public var giveUpAfter: Duration
        /// How long Follow-up takes a question without the wake phrase.
        public var followUpWindow: Duration
        /// After an interruption this long, a notification offers to resume: iOS may suspend the app during
        /// a call, and doesn't always say that it ended.
        public var longInterruptionAfter: Duration
        /// With the glasses off this long, listening stops: a forgotten pause must not keep the microphone.
        public var glassesOffLimit: Duration

        public init(
            stillWorkingAfter: Duration = .seconds(30),
            giveUpAfter: Duration = .seconds(120),
            followUpWindow: Duration = .seconds(6),
            longInterruptionAfter: Duration = .seconds(20),
            glassesOffLimit: Duration = .seconds(600)
        ) {
            self.stillWorkingAfter = stillWorkingAfter
            self.giveUpAfter = giveUpAfter
            self.followUpWindow = followUpWindow
            self.longInterruptionAfter = longInterruptionAfter
            self.glassesOffLimit = glassesOffLimit
        }
    }

    /// Why listening is paused. Both can hold at once; listening resumes when neither does.
    public struct PauseReasons: OptionSet, Sendable, Hashable {
        public let rawValue: Int

        public init(rawValue: Int) {
            self.rawValue = rawValue
        }

        /// A phone call, Siri or "Hey Meta" took the audio.
        public static let interruption = PauseReasons(rawValue: 1 << 0)
        /// The glasses were taken off. The microphone stays open, because without it iOS would suspend a
        /// locked phone's app, and only the wake phrase counts: it means that they are worn after all.
        public static let glassesOff = PauseReasons(rawValue: 1 << 1)
    }

    public enum State: Sendable, Equatable {
        /// Nothing is listening.
        case off
        /// Listening for the wake phrase.
        case armed
        /// Transcribing the request until you stop talking.
        case capturing
        /// Waiting for the reply's first sentence. `unsent` holds a request captured while the
        /// gateway was unreachable, sent when the connection returns.
        case thinking(unsent: String?)
        /// The reply plays.
        case speaking
        /// A short window to ask again without the wake phrase.
        case followUp
        case paused(PauseReasons)
    }

    public enum Timer: Sendable, Equatable, CaseIterable {
        case stillWorking
        case giveUp
        case followUp
        case longInterruption
        case glassesOff
    }

    public enum Cue: Sendable, Equatable, CaseIterable {
        case armed
        case capturing
        case sent
        case stillWorking
        case error
        /// Nothing is listening any more.
        case stopped
        /// Spoken: "listening again", after an interruption or a lost microphone.
        case listeningAgain
        /// A message that you didn't ask for follows.
        case briefing
    }

    public enum Event: Sendable, Equatable {
        /// You started Pocket mode with the app on screen, or tapped "Tap to resume".
        case start
        /// "Stop OpenVision".
        case stop
        /// The wake phrase was heard. With the glasses off too: then their worn state is wrong.
        case wake
        /// You started talking (used in Follow-up).
        case speechStarted
        /// You stopped talking; the request is what you said. A request that is only a stop word
        /// is taken as `stopCommand`.
        case speechEnded(request: String)
        /// What you said was only a stop word, such as "stop" heard while a reply plays.
        case stopCommand
        /// The reply's first sentence is ready to speak.
        case firstSentence
        /// The reply ended and everything it gave the speaker has played.
        case replyEnded
        /// The reply ended with an error.
        case replyFailed(message: String?)
        /// The request needed a photo and there is none, so it wasn't sent. `hadRun` is what the send said:
        /// an earlier run was still going.
        case photoRefused(message: String, hadRun: Bool)
        /// A message that you didn't ask for can be spoken now.
        case briefing
        /// All of it was heard.
        case briefingEnded
        /// Speech of more than about 600 ms while a reply plays.
        case bargeIn
        case interruptionBegan
        /// It ended, or the app is back on screen: try the microphone.
        case interruptionEnded
        /// The microphone runs again after an interruption.
        case microphoneReturned
        /// iOS wouldn't start the microphone again.
        case microphoneRefused
        /// The glasses' Bluetooth went, and another microphone took over.
        case microphoneMoved
        case glassesOff
        case glassesOn
        case connectionLost
        case connectionRestored
        case timeout(Timer)
    }

    public enum Action: Sendable, Equatable {
        case startListening
        /// Lets the microphone go, with the stopped cue. The session stays set up.
        case pauseListening
        /// Answered with `microphoneReturned` or `microphoneRefused`.
        case resumeListening
        /// Lets everything go, with the stopped cue.
        case stopListening
        case play(Cue)
        /// `chat.send`; `interruptRun` asks for queueMode `interrupt`, because an earlier run is
        /// still going (docs/fork/PLAN.md section 6).
        case send(request: String, interruptRun: Bool)
        /// `chat.abort` for the session.
        case abortRun
        case stopPlayback
        /// Speak a short version of the gateway's error message.
        case speakError(String?)
        /// Speak all of it.
        case speak(String)
        case startTimer(Timer, Duration)
        case cancelTimers
        /// "Listening stopped. Tap to resume."
        case postResumeNotification
        case logMicrophoneRefused
    }

    public let settings: Settings
    public private(set) var state: State
    /// The gateway connection, as `GatewayClient` last reported it.
    public private(set) var isConnected: Bool
    /// A request was sent and its run hasn't ended, even if the app stopped waiting for it.
    public private(set) var runInProgress: Bool
    /// What is spoken, or what you answer, is a message that you didn't ask for. Then stopping or
    /// interrupting ends only the sound: no run is yours to abort (docs/fork/DECISIONS.md 136).
    public private(set) var isBriefing = false
    /// Set while the glasses say "not worn" and the wake phrase has said otherwise.
    private var wrongWornState: WrongWornState?

    /// Glasses left off, with a voice nearby that said the wake phrase, must still stop Pocket mode. So
    /// `glassesOffLimit` goes on, counted from the last turn.
    private struct WrongWornState: Sendable, Equatable {
        /// The timer runs.
        var isCounting = false
        /// The time was over during a request or a reply.
        var isOver = false
        /// A turn began since the timer started.
        var hadTurn = false
    }

    public init(settings: Settings = Settings(), isConnected: Bool) {
        self.init(state: .off, isConnected: isConnected, runInProgress: false, settings: settings)
    }

    init(state: State, isConnected: Bool, runInProgress: Bool, settings: Settings = Settings()) {
        self.state = state
        self.isConnected = isConnected
        self.runInProgress = runInProgress
        self.settings = settings
    }

    /// Applies `event` and returns the actions to take, in order.
    public mutating func handle(_ event: Event) -> [Action] {
        let old = state
        let actions = apply(event)
        switch state {
        case .speaking, .followUp, .capturing: break
        case .off, .armed, .thinking, .paused: isBriefing = false
        }
        return actions + limitWrongWornState(from: old, event, actions)
    }

    private mutating func apply(_ event: Event) -> [Action] {
        switch event {
        case .start, .stop, .microphoneRefused, .microphoneMoved:
            lifecycle(event)
        case .wake, .speechStarted, .speechEnded, .stopCommand, .bargeIn:
            listening(event)
        case .firstSentence, .replyEnded, .replyFailed, .photoRefused, .timeout:
            reply(event)
        case .briefing, .briefingEnded:
            briefing(event)
        case .interruptionBegan, .interruptionEnded, .microphoneReturned, .glassesOff, .glassesOn:
            pausing(event)
        case .connectionLost, .connectionRestored:
            connection(event)
        }
    }

    private func startTimer(_ timer: Timer) -> Action {
        switch timer {
        case .stillWorking: .startTimer(.stillWorking, settings.stillWorkingAfter)
        case .giveUp: .startTimer(.giveUp, settings.giveUpAfter)
        case .followUp: .startTimer(.followUp, settings.followUpWindow)
        case .longInterruption: .startTimer(.longInterruption, settings.longInterruptionAfter)
        case .glassesOff: .startTimer(.glassesOff, settings.glassesOffLimit)
        }
    }

    private mutating func move(to state: State, _ actions: [Action]) -> [Action] {
        self.state = state
        return actions
    }
}

// MARK: Transitions

extension PocketMode {
    private mutating func lifecycle(_ event: Event) -> [Action] {
        switch (event, state) {
        case (.start, .off):
            return move(to: .armed, [.startListening, .play(.armed)])
        case (.stop, .off), (.start, _), (.microphoneRefused, .off):
            return []
        case (.stop, _):
            return move(to: .off, [.cancelTimers, .stopPlayback, .stopListening])
        case (.microphoneRefused, _):
            return move(to: .off, [
                .cancelTimers, .stopPlayback, .stopListening, .postResumeNotification, .logMicrophoneRefused
            ])
        case (.microphoneMoved, .armed):
            return [.play(.listeningAgain)]
        default:
            return []
        }
    }

    private mutating func listening(_ event: Event) -> [Action] {
        switch (event, state) {
        case (.wake, _):
            return wake()
        case (.speechStarted, .followUp):
            return move(to: .capturing, [.cancelTimers, .play(.capturing)])
        case let (.speechEnded(request), .capturing):
            return speechEnded(request)
        case (.stopCommand, _):
            return stopCommand()
        case (.bargeIn, .speaking):
            return interrupt()
        default:
            return []
        }
    }

    /// You talk over what is being spoken.
    private mutating func interrupt() -> [Action] {
        guard !isBriefing else { return move(to: .capturing, [.stopPlayback, .play(.capturing)]) }
        runInProgress = false
        return move(to: .capturing, [.stopPlayback, .abortRun, .play(.capturing)])
    }

    private mutating func briefing(_ event: Event) -> [Action] {
        switch (event, state) {
        case (.briefing, .armed):
            isBriefing = true
            return move(to: .speaking, [.play(.briefing)])
        case (.briefingEnded, .speaking) where isBriefing:
            return move(to: .followUp, [startTimer(.followUp)])
        default:
            return []
        }
    }

    private mutating func reply(_ event: Event) -> [Action] {
        switch (event, state) {
        case (.firstSentence, .thinking(unsent: nil)):
            return move(to: .speaking, [.cancelTimers])
        case (.replyEnded, .thinking(unsent: nil)):
            runInProgress = false
            return move(to: .followUp, [.cancelTimers, startTimer(.followUp)])
        case (.replyEnded, .speaking) where !isBriefing:
            runInProgress = false
            return move(to: .followUp, [startTimer(.followUp)])
        case let (.replyFailed(message), .thinking(unsent: nil)):
            runInProgress = false
            return move(to: .armed, [.cancelTimers, .play(.error), .speakError(message)])
        case let (.replyFailed(message), .speaking) where !isBriefing:
            runInProgress = false
            return move(to: .armed, [.play(.error), .speakError(message)])
        case let (.photoRefused(message, hadRun), .thinking(unsent: nil)):
            runInProgress = hadRun
            return move(to: .armed, [.cancelTimers, .play(.error), .speak(message)])
        case (.replyEnded, _), (.replyFailed, _):
            // A run the app stopped waiting for ended: only the flag changes.
            runInProgress = false
            return []
        case let (.timeout(timer), _):
            return timeout(timer)
        default:
            return []
        }
    }

    private mutating func pausing(_ event: Event) -> [Action] {
        switch event {
        case .glassesOff where wrongWornState != nil:
            []
        case .interruptionBegan:
            pause(.interruption)
        case .interruptionEnded:
            isPaused(by: .interruption) ? [.resumeListening] : []
        case .microphoneReturned:
            resume(.interruption, cue: .listeningAgain)
        case .glassesOff:
            pause(.glassesOff)
        case .glassesOn:
            resume(.glassesOff, cue: .armed)
        default:
            []
        }
    }

    private mutating func connection(_ event: Event) -> [Action] {
        isConnected = event == .connectionRestored
        guard isConnected, case let .thinking(unsent?) = state else { return [] }
        return move(to: .thinking(unsent: nil), send(unsent))
    }

    private mutating func wake() -> [Action] {
        switch state {
        case .armed:
            return move(to: .capturing, [.play(.capturing)])
        case .thinking:
            // The run keeps going: the next request steers it with queueMode interrupt.
            return move(to: .capturing, [.cancelTimers, .play(.capturing)])
        case .speaking:
            return interrupt()
        case .followUp:
            return move(to: .capturing, [.cancelTimers, .play(.capturing)])
        case .paused(.glassesOff):
            wrongWornState = WrongWornState()
            return move(to: .capturing, [.cancelTimers, .play(.capturing)])
        case .off, .capturing, .paused:
            return []
        }
    }

    /// What `wrongWornState` adds to a transition: its timer, or the stop when the time was over.
    private mutating func limitWrongWornState(from old: State, _ event: Event, _ actions: [Action]) -> [Action] {
        guard var wrong = wrongWornState else { return [] }
        defer { wrongWornState = state == .off || event == .glassesOn ? nil : wrong }
        if event == .glassesOn { return [] }
        if actions.contains(.cancelTimers) { wrong.isCounting = false }
        if case .thinking = state { wrong.hadTurn = true }
        if actions.contains(.abortRun) { wrong.hadTurn = true }
        if event == .timeout(.glassesOff) {
            wrong.isCounting = false
            wrong.isOver = true
        }
        let isFirst = old == .paused(.glassesOff) && state == .capturing
        guard isFirst || state == .armed else { return [] }
        if wrong.isOver, !wrong.hadTurn {
            return stayedOff()
        }
        guard wrong.hadTurn || !wrong.isCounting else { return [] }
        wrong = WrongWornState(isCounting: true)
        return [startTimer(.glassesOff)]
    }

    private mutating func stayedOff() -> [Action] {
        move(to: .off, [.cancelTimers, .stopPlayback, .stopListening, .postResumeNotification])
    }

    private mutating func speechEnded(_ request: String) -> [Action] {
        if StopCommand.isStopCommand(request) {
            return stopCommand()
        }
        let request = StopCommand.trimJS(request)
        guard SpokenRequest.hasWords(request) else {
            return move(to: .armed, [])
        }
        let timers = [startTimer(.stillWorking), startTimer(.giveUp)]
        guard isConnected else {
            return move(to: .thinking(unsent: request), timers)
        }
        return move(to: .thinking(unsent: nil), send(request) + timers)
    }

    /// Sends `request`, steering a run that is still going.
    private mutating func send(_ request: String) -> [Action] {
        let interrupt = runInProgress
        runInProgress = true
        return [.send(request: request, interruptRun: interrupt), .play(.sent)]
    }

    private mutating func stopCommand() -> [Action] {
        let abort: [Action] = isBriefing ? [] : [.abortRun]
        let actions: [Action]
        switch state {
        case .capturing:
            actions = abort
        case .thinking:
            // Nothing was playing, so the sound is all that tells you it worked.
            actions = [.cancelTimers, .abortRun, .play(.armed)]
        case .followUp:
            actions = [.cancelTimers] + abort
        case .speaking:
            actions = [.stopPlayback] + abort
        case .off, .armed, .paused:
            return []
        }
        if !isBriefing { runInProgress = false }
        return move(to: .armed, actions)
    }

    private mutating func timeout(_ timer: Timer) -> [Action] {
        switch (state, timer) {
        case (.thinking, .stillWorking):
            return [.play(.stillWorking)]
        case (.thinking(unsent: nil), .giveUp):
            // The run isn't aborted: its reply still lands in the chat.
            return move(to: .armed, [.cancelTimers, .play(.armed)])
        case (.thinking, .giveUp):
            return move(to: .armed, [.cancelTimers, .play(.error)])
        case (.followUp, .followUp):
            return move(to: .armed, [])
        case (_, .longInterruption) where isPaused(by: .interruption):
            return [.postResumeNotification]
        case (_, .glassesOff) where isPaused(by: .glassesOff):
            return stayedOff()
        default:
            return []
        }
    }

    private func isPaused(by reason: PauseReasons) -> Bool {
        guard case let .paused(reasons) = state else { return false }
        return reasons.contains(reason)
    }

    private mutating func pause(_ reason: PauseReasons) -> [Action] {
        let isInterruption = reason == .interruption
        switch state {
        case .off:
            return []
        case let .paused(reasons):
            // An interruption that starts again ends an attempt to resume.
            guard isInterruption || !reasons.contains(reason) else { return [] }
            return move(
                to: .paused(reasons.union(reason)),
                isInterruption ? [.pauseListening, startTimer(.longInterruption)] : [startTimer(.glassesOff)]
            )
        case .armed, .capturing, .thinking, .speaking, .followUp:
            let quiet: [Action] = isInterruption ? [.pauseListening] : [.play(.stopped)]
            return move(
                to: .paused(reason),
                [.cancelTimers, .stopPlayback] + quiet + [startTimer(isInterruption ? .longInterruption : .glassesOff)]
            )
        }
    }

    private mutating func resume(_ reason: PauseReasons, cue: Cue) -> [Action] {
        guard case let .paused(reasons) = state, reasons.contains(reason) else { return [] }
        let remaining = reasons.subtracting(reason)
        guard remaining.isEmpty else {
            return move(to: .paused(remaining), [])
        }
        return move(to: .armed, [.cancelTimers, .play(cue)])
    }
}
