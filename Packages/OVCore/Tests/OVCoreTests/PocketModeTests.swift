// OpenVision OC - PocketModeTests.swift
// The Pocket-mode state machine (docs/fork/PLAN.md sections 7 and 12; docs/fork/DECISIONS.md 56):
// a table of every state and event pair that does something, and a check that every other pair
// changes nothing; then the connection and run flags, and whole sequences: a reply, a request
// captured offline, a run that outlasts Thinking, a phone call, glasses taken off.

@testable import OVCore
import Testing

struct PocketModeTests {
    typealias State = PocketMode.State
    typealias Event = PocketMode.Event
    typealias Action = PocketMode.Action

    static let question = "What's on today?"
    static let error = "Model unavailable"

    static let states: [State] = [
        .off, .armed, .capturing, .thinking(unsent: nil), .thinking(unsent: question), .speaking, .followUp,
        .paused(.interruption), .paused(.glassesOff), .paused([.interruption, .glassesOff])
    ]

    static let events: [Event] = [
        .start, .stop, .wake, .speechStarted, .speechEnded(request: question), .speechEnded(request: "  "),
        .speechEnded(request: "Stop."), .speechEnded(request: "."), .stopCommand, .firstSentence, .replyEnded,
        .replyFailed(message: error),
        .bargeIn, .interruptionBegan, .interruptionEnded, .microphoneRefused, .glassesOff, .glassesOn,
        .microphoneReturned, .microphoneMoved, .connectionLost, .connectionRestored, .timeout(.stillWorking),
        .timeout(.giveUp), .timeout(.followUp), .timeout(.longInterruption), .timeout(.glassesOff),
        .briefing, .briefingEnded
    ]

    struct Row: Sendable, CustomTestStringConvertible {
        let from: State
        let event: Event
        let next: State
        let actions: [Action]
        var connected = true
        var running = false

        var testDescription: String {
            "\(from) + \(event)\(connected ? "" : ", offline")\(running ? ", run going" : "")"
        }
    }

    static let longInterruption = Action.startTimer(.longInterruption, .seconds(20))
    static let glassesTimer = Action.startTimer(.glassesOff, .seconds(600))
    static let pause: [Action] = [.cancelTimers, .stopPlayback, .pauseListening, longInterruption]
    static let takeOff: [Action] = [.cancelTimers, .stopPlayback, .play(.stopped), glassesTimer]
    static let toOff: [Action] = [.cancelTimers, .stopPlayback, .stopListening]
    static let refused: [Action] = toOff + [.postResumeNotification, .logMicrophoneRefused]
    static let forgotten: [Action] = toOff + [.postResumeNotification]
    static let thinkingTimers: [Action] = [
        .startTimer(.stillWorking, .seconds(30)), .startTimer(.giveUp, .seconds(120))
    ]

    /// Every pair that changes something, with the default flags (connected, no run going), and a
    /// few with other flags. Pairs not here must change nothing.
    static let rows: [Row] = [
        Row(from: .off, event: .start, next: .armed, actions: [.startListening, .play(.armed)]),

        Row(from: .armed, event: .stop, next: .off, actions: toOff),
        Row(from: .armed, event: .wake, next: .capturing, actions: [.play(.capturing)]),
        Row(from: .armed, event: .interruptionBegan, next: .paused(.interruption), actions: pause),
        Row(from: .armed, event: .glassesOff, next: .paused(.glassesOff), actions: takeOff),
        Row(from: .armed, event: .microphoneRefused, next: .off, actions: refused),
        Row(from: .armed, event: .microphoneMoved, next: .armed, actions: [.play(.listeningAgain)]),
        Row(from: .armed, event: .briefing, next: .speaking, actions: [.play(.briefing)]),

        Row(from: .capturing, event: .stop, next: .off, actions: toOff),
        Row(from: .capturing, event: .microphoneRefused, next: .off, actions: refused),
        Row(
            from: .capturing, event: .speechEnded(request: question), next: .thinking(unsent: nil),
            actions: [.send(request: question, interruptRun: false), .play(.sent)] + thinkingTimers
        ),
        Row(
            from: .capturing, event: .speechEnded(request: question), next: .thinking(unsent: nil),
            actions: [.send(request: question, interruptRun: true), .play(.sent)] + thinkingTimers,
            running: true
        ),
        Row(
            from: .capturing, event: .speechEnded(request: question), next: .thinking(unsent: question),
            actions: thinkingTimers, connected: false
        ),
        Row(from: .capturing, event: .speechEnded(request: "  "), next: .armed, actions: []),
        Row(from: .capturing, event: .speechEnded(request: "."), next: .armed, actions: []),
        Row(from: .capturing, event: .speechEnded(request: "Stop."), next: .armed, actions: [.abortRun]),
        Row(from: .capturing, event: .stopCommand, next: .armed, actions: [.abortRun]),
        Row(from: .capturing, event: .interruptionBegan, next: .paused(.interruption), actions: pause),
        Row(from: .capturing, event: .glassesOff, next: .paused(.glassesOff), actions: takeOff),

        Row(from: .thinking(unsent: nil), event: .stop, next: .off, actions: toOff),
        Row(from: .thinking(unsent: nil), event: .microphoneRefused, next: .off, actions: refused),
        Row(from: .thinking(unsent: nil), event: .wake, next: .capturing, actions: [.cancelTimers, .play(.capturing)]),
        Row(
            from: .thinking(unsent: nil), event: .stopCommand, next: .armed,
            actions: [.cancelTimers, .abortRun, .play(.armed)]
        ),
        Row(from: .thinking(unsent: nil), event: .firstSentence, next: .speaking, actions: [.cancelTimers]),
        Row(
            from: .thinking(unsent: nil), event: .replyEnded, next: .followUp,
            actions: [.cancelTimers, .startTimer(.followUp, .seconds(6))]
        ),
        Row(
            from: .thinking(unsent: nil), event: .replyFailed(message: error), next: .armed,
            actions: [.cancelTimers, .play(.error), .speakError(error)]
        ),
        Row(from: .thinking(unsent: nil), event: .interruptionBegan, next: .paused(.interruption), actions: pause),
        Row(from: .thinking(unsent: nil), event: .glassesOff, next: .paused(.glassesOff), actions: takeOff),
        Row(
            from: .thinking(unsent: nil), event: .timeout(.stillWorking), next: .thinking(unsent: nil),
            actions: [.play(.stillWorking)]
        ),
        Row(from: .thinking(unsent: nil), event: .timeout(.giveUp), next: .armed,
            actions: [.cancelTimers, .play(.armed)]),

        Row(from: .thinking(unsent: question), event: .stop, next: .off, actions: toOff),
        Row(from: .thinking(unsent: question), event: .microphoneRefused, next: .off, actions: refused),
        Row(
            from: .thinking(unsent: question), event: .wake, next: .capturing,
            actions: [.cancelTimers, .play(.capturing)]
        ),
        Row(
            from: .thinking(unsent: question), event: .stopCommand, next: .armed,
            actions: [.cancelTimers, .abortRun, .play(.armed)]
        ),
        Row(from: .thinking(unsent: question), event: .interruptionBegan, next: .paused(.interruption), actions: pause),
        Row(from: .thinking(unsent: question), event: .glassesOff, next: .paused(.glassesOff), actions: takeOff),
        Row(
            from: .thinking(unsent: question), event: .connectionRestored, next: .thinking(unsent: nil),
            actions: [.send(request: question, interruptRun: false), .play(.sent)]
        ),
        Row(
            from: .thinking(unsent: question), event: .timeout(.stillWorking), next: .thinking(unsent: question),
            actions: [.play(.stillWorking)]
        ),
        Row(from: .thinking(unsent: question), event: .timeout(.giveUp), next: .armed,
            actions: [.cancelTimers, .play(.error)]),

        Row(from: .speaking, event: .stop, next: .off, actions: toOff),
        Row(from: .speaking, event: .microphoneRefused, next: .off, actions: refused),
        Row(from: .speaking, event: .wake, next: .capturing, actions: [.stopPlayback, .abortRun, .play(.capturing)]),
        Row(from: .speaking, event: .bargeIn, next: .capturing, actions: [.stopPlayback, .abortRun, .play(.capturing)]),
        Row(from: .speaking, event: .stopCommand, next: .armed, actions: [.stopPlayback, .abortRun]),
        Row(from: .speaking, event: .replyEnded, next: .followUp, actions: [.startTimer(.followUp, .seconds(6))]),
        Row(
            from: .speaking, event: .replyFailed(message: error), next: .armed,
            actions: [.play(.error), .speakError(error)]
        ),
        Row(from: .speaking, event: .interruptionBegan, next: .paused(.interruption), actions: pause),
        Row(from: .speaking, event: .glassesOff, next: .paused(.glassesOff), actions: takeOff),

        Row(from: .followUp, event: .stop, next: .off, actions: toOff),
        Row(from: .followUp, event: .microphoneRefused, next: .off, actions: refused),
        Row(from: .followUp, event: .wake, next: .capturing, actions: [.cancelTimers, .play(.capturing)]),
        Row(from: .followUp, event: .speechStarted, next: .capturing, actions: [.cancelTimers, .play(.capturing)]),
        Row(from: .followUp, event: .stopCommand, next: .armed, actions: [.cancelTimers, .abortRun]),
        Row(from: .followUp, event: .timeout(.followUp), next: .armed, actions: []),
        Row(from: .followUp, event: .interruptionBegan, next: .paused(.interruption), actions: pause),
        Row(from: .followUp, event: .glassesOff, next: .paused(.glassesOff), actions: takeOff),

        Row(from: .paused(.interruption), event: .stop, next: .off, actions: toOff),
        Row(from: .paused(.interruption), event: .interruptionBegan, next: .paused(.interruption),
            actions: [.pauseListening, longInterruption]),
        Row(from: .paused(.interruption), event: .interruptionEnded, next: .paused(.interruption),
            actions: [.resumeListening]),
        Row(from: .paused(.interruption), event: .microphoneReturned, next: .armed,
            actions: [.cancelTimers, .play(.listeningAgain)]),
        Row(from: .paused(.interruption), event: .glassesOff, next: .paused([.interruption, .glassesOff]),
            actions: [glassesTimer]),
        Row(from: .paused(.interruption), event: .microphoneRefused, next: .off, actions: refused),
        Row(from: .paused(.interruption), event: .timeout(.longInterruption), next: .paused(.interruption),
            actions: [.postResumeNotification]),

        Row(from: .paused(.glassesOff), event: .stop, next: .off, actions: toOff),
        Row(from: .paused(.glassesOff), event: .wake, next: .capturing,
            actions: [.cancelTimers, .play(.capturing), glassesTimer]),
        Row(from: .paused(.glassesOff), event: .glassesOn, next: .armed,
            actions: [.cancelTimers, .play(.armed)]),
        Row(from: .paused(.glassesOff), event: .interruptionBegan, next: .paused([.interruption, .glassesOff]),
            actions: [.pauseListening, longInterruption]),
        Row(from: .paused(.glassesOff), event: .microphoneRefused, next: .off, actions: refused),
        Row(from: .paused(.glassesOff), event: .timeout(.glassesOff), next: .off, actions: forgotten),

        Row(from: .paused([.interruption, .glassesOff]), event: .stop, next: .off, actions: toOff),
        Row(from: .paused([.interruption, .glassesOff]), event: .interruptionBegan,
            next: .paused([.interruption, .glassesOff]), actions: [.pauseListening, longInterruption]),
        Row(from: .paused([.interruption, .glassesOff]), event: .interruptionEnded,
            next: .paused([.interruption, .glassesOff]), actions: [.resumeListening]),
        Row(from: .paused([.interruption, .glassesOff]), event: .microphoneReturned, next: .paused(.glassesOff),
            actions: []),
        Row(from: .paused([.interruption, .glassesOff]), event: .glassesOn, next: .paused(.interruption),
            actions: []),
        Row(from: .paused([.interruption, .glassesOff]), event: .microphoneRefused, next: .off, actions: refused),
        Row(from: .paused([.interruption, .glassesOff]), event: .timeout(.longInterruption),
            next: .paused([.interruption, .glassesOff]), actions: [.postResumeNotification]),
        Row(from: .paused([.interruption, .glassesOff]), event: .timeout(.glassesOff), next: .off, actions: forgotten)
    ]

    /// Ends speech with `request` and returns the first action it asks for: the send, if any.
    private static func send(_ mode: inout PocketMode, _ request: String) -> Action? {
        mode.handle(.speechEnded(request: request)).first
    }

    private static func machine(_ state: State, connected: Bool = true, running: Bool = false) -> PocketMode {
        PocketMode(state: state, isConnected: connected, runInProgress: running)
    }

    @Test("Each listed state and event pair gives its state and actions", arguments: rows)
    func transition(row: Row) {
        var mode = Self.machine(row.from, connected: row.connected, running: row.running)
        let actions = mode.handle(row.event)
        #expect(mode.state == row.next)
        #expect(actions == row.actions)
    }

    @Test("Every pair not in the table changes nothing", arguments: states)
    func unlistedPairsDoNothing(state: State) {
        for event in Self.events {
            let listed = Self.rows.contains { $0.from == state && $0.event == event && $0.connected && !$0.running }
            guard !listed else { continue }
            var mode = Self.machine(state)
            let actions = mode.handle(event)
            #expect(mode.state == state, "\(state) + \(event)")
            #expect(actions.isEmpty, "\(state) + \(event)")
        }
    }

    /// Speaking a message you didn't ask for, while a run of yours that it stopped waiting for goes on.
    private static func briefing() -> PocketMode {
        var mode = machine(.armed, running: true)
        _ = mode.handle(.briefing)
        return mode
    }

    @Test("A briefing is spoken, then you can ask about it without the wake phrase")
    func briefingToTheEnd() {
        var mode = Self.briefing()
        #expect(mode.state == .speaking)
        #expect(mode.isBriefing)
        #expect(mode.handle(.briefingEnded) == [.startTimer(.followUp, .seconds(6))])
        #expect(mode.state == .followUp)
        #expect(mode.handle(.speechStarted) == [.cancelTimers, .play(.capturing)])
        #expect(mode.handle(.speechEnded(request: Self.question)).first
            == .send(request: Self.question, interruptRun: true), "the run it didn't touch")
        #expect(!mode.isBriefing)
    }

    @Test("Stopping or interrupting a briefing ends only the sound: no run is aborted")
    func briefingStopped() {
        var mode = Self.briefing()
        #expect(mode.handle(.stopCommand) == [.stopPlayback])
        #expect(mode.state == .armed)
        #expect(mode.runInProgress)
        #expect(!mode.isBriefing)

        for event in [Event.wake, .bargeIn] {
            var mode = Self.briefing()
            #expect(mode.handle(event) == [.stopPlayback, .play(.capturing)])
            #expect(mode.state == .capturing)
            #expect(mode.handle(.speechEnded(request: "Stop.")).isEmpty, "you meant the briefing")
            #expect(mode.state == .armed)
            #expect(mode.runInProgress)
        }

        var heard = Self.briefing()
        _ = heard.handle(.briefingEnded)
        #expect(heard.handle(.stopCommand) == [.cancelTimers])
        #expect(heard.runInProgress)
    }

    @Test("An older run that ends during a briefing doesn't end the briefing")
    func runEndsDuringABriefing() {
        for event in [Event.replyEnded, .replyFailed(message: Self.error)] {
            var mode = Self.briefing()
            #expect(mode.handle(event).isEmpty)
            #expect(mode.state == .speaking)
            #expect(!mode.runInProgress)
        }
    }

    @Test("A pause ends a briefing, and the next reply is an ordinary one")
    func briefingPaused() {
        var mode = Self.briefing()
        #expect(mode.handle(.glassesOff) == Self.takeOff)
        #expect(!mode.isBriefing)
        _ = mode.handle(.glassesOn)
        _ = mode.handle(.wake)
        _ = mode.handle(.speechEnded(request: Self.question))
        _ = mode.handle(.firstSentence)
        #expect(mode.handle(.stopCommand) == [.stopPlayback, .abortRun])
    }

    @Test("The table names only sample states and events")
    func tableUsesSamples() {
        for row in Self.rows {
            #expect(Self.states.contains(row.from), "\(row.testDescription)")
            #expect(Self.events.contains(row.event), "\(row.testDescription)")
        }
    }

    @Test("A lost or restored connection sets the flag in every state, and nothing stops")
    func connectionFlag() {
        for state in Self.states {
            var mode = Self.machine(state)
            #expect(mode.handle(.connectionLost).isEmpty)
            #expect(mode.state == state)
            #expect(!mode.isConnected)
            _ = mode.handle(.connectionRestored)
            #expect(mode.isConnected)
        }
    }

    @Test("A run's end clears the run flag in every state; a barge-in or stop command aborts it")
    func runFlag() {
        for state in Self.states {
            for event in [Event.replyEnded, .replyFailed(message: nil)] {
                var mode = Self.machine(state, running: true)
                _ = mode.handle(event)
                #expect(!mode.runInProgress, "\(state) + \(event)")
            }
        }
        for (state, event) in [(State.speaking, Event.bargeIn), (.speaking, .wake), (.capturing, .stopCommand)] {
            var mode = Self.machine(state, running: true)
            _ = mode.handle(event)
            #expect(!mode.runInProgress, "\(state) + \(event)")
        }
        for state in [State.armed, .capturing, .thinking(unsent: nil), .speaking, .followUp] {
            var mode = Self.machine(state, running: true)
            _ = mode.handle(.interruptionBegan)
            #expect(mode.runInProgress, "a phone call in \(state) keeps the run")
        }
    }
}

// MARK: Sequences

extension PocketModeTests {
    @Test("A question, its reply, and the follow-up window closing")
    func reply() {
        var mode = PocketMode(isConnected: true)
        #expect(mode.handle(.start) == [.startListening, .play(.armed)])
        #expect(mode.handle(.wake) == [.play(.capturing)])
        #expect(Self.send(&mode, " \(Self.question) ") == .send(request: Self.question, interruptRun: false))
        #expect(mode.runInProgress)
        #expect(mode.handle(.firstSentence) == [.cancelTimers])
        #expect(mode.state == .speaking)
        #expect(mode.handle(.replyEnded) == [.startTimer(.followUp, .seconds(6))])
        #expect(!mode.runInProgress)
        #expect(mode.handle(.timeout(.stillWorking)).isEmpty)
        #expect(mode.handle(.timeout(.followUp)).isEmpty)
        #expect(mode.state == .armed)
    }

    @Test("A request captured offline waits in Thinking and is sent when the connection returns")
    func offlineCapture() {
        var mode = PocketMode(isConnected: false)
        _ = mode.handle(.start)
        _ = mode.handle(.wake)
        #expect(mode.handle(.speechEnded(request: Self.question)) == Self.thinkingTimers)
        #expect(mode.state == .thinking(unsent: Self.question))
        #expect(!mode.runInProgress)
        #expect(mode.handle(.firstSentence).isEmpty)
        #expect(mode.handle(.connectionRestored) == [.send(request: Self.question, interruptRun: false), .play(.sent)])
        #expect(mode.state == .thinking(unsent: nil))
        #expect(mode.runInProgress)
        #expect(mode.handle(.firstSentence) == [.cancelTimers])
    }

    @Test("A slow run: still working at 30 s, then Armed at 2 min without an abort; the next request interrupts it")
    func slowRun() {
        var mode = PocketMode(isConnected: true)
        _ = mode.handle(.start)
        _ = mode.handle(.wake)
        _ = mode.handle(.speechEnded(request: "Research the cheapest flights to Pune"))
        #expect(mode.handle(.timeout(.stillWorking)) == [.play(.stillWorking)])
        #expect(mode.state == .thinking(unsent: nil))
        let giveUp = mode.handle(.timeout(.giveUp))
        #expect(giveUp == [.cancelTimers, .play(.armed)])
        #expect(!giveUp.contains(.abortRun))
        #expect(mode.state == .armed)
        #expect(mode.runInProgress)
        // The late reply isn't spoken: its sentences change nothing in Armed.
        #expect(mode.handle(.firstSentence).isEmpty)
        _ = mode.handle(.wake)
        #expect(Self.send(&mode, Self.question) == .send(request: Self.question, interruptRun: true))
        // That run ends; the late end of the first one changes nothing more.
        _ = mode.handle(.replyEnded)
        _ = mode.handle(.timeout(.followUp))
        #expect(mode.handle(.replyEnded).isEmpty)
        _ = mode.handle(.wake)
        #expect(Self.send(&mode, Self.question) == .send(request: Self.question, interruptRun: false))
    }

    @Test("The late end of a run Thinking gave up on clears the flag, so the next request doesn't interrupt")
    func lateEndInArmed() {
        var mode = Self.machine(.thinking(unsent: nil), running: true)
        _ = mode.handle(.timeout(.giveUp))
        #expect(mode.handle(.replyEnded).isEmpty)
        #expect(mode.state == .armed)
        #expect(!mode.runInProgress)
        _ = mode.handle(.wake)
        #expect(Self.send(&mode, Self.question) == .send(request: Self.question, interruptRun: false))
    }

    @Test("Waking during Thinking steers the run instead of aborting it")
    func wakeWhileThinking() {
        var mode = Self.machine(.thinking(unsent: nil), running: true)
        #expect(mode.handle(.wake) == [.cancelTimers, .play(.capturing)])
        #expect(mode.runInProgress)
        #expect(Self.send(&mode, "Make it shorter") == .send(request: "Make it shorter", interruptRun: true))
    }

    @Test("Settings set the timers' durations")
    func settings() {
        let settings = PocketMode.Settings(
            stillWorkingAfter: .seconds(45),
            giveUpAfter: .seconds(300),
            followUpWindow: .seconds(8)
        )
        var mode = PocketMode(settings: settings, isConnected: true)
        _ = mode.handle(.start)
        _ = mode.handle(.wake)
        let sent = mode.handle(.speechEnded(request: Self.question))
        #expect(sent.contains(.startTimer(.stillWorking, .seconds(45))))
        #expect(sent.contains(.startTimer(.giveUp, .seconds(300))))
        #expect(mode.handle(.replyEnded) == [.cancelTimers, .startTimer(.followUp, .seconds(8))])
        #expect(PocketMode.Settings() == PocketMode.Settings(
            stillWorkingAfter: .seconds(30), giveUpAfter: .seconds(120), followUpWindow: .seconds(6)
        ))
    }

    @Test("A phone call mid-reply, then the glasses off before it ends: listening resumes only when both are over")
    func callThenGlassesOff() {
        var mode = Self.machine(.speaking, running: true)
        #expect(mode.handle(.interruptionBegan) == Self.pause)
        #expect(mode.handle(.glassesOff) == [Self.glassesTimer])
        // The microphone comes back, for the wake phrase only.
        #expect(mode.handle(.interruptionEnded) == [.resumeListening])
        #expect(mode.handle(.microphoneReturned).isEmpty)
        #expect(mode.state == .paused(.glassesOff))
        #expect(mode.handle(.glassesOn) == [.cancelTimers, .play(.armed)])
        #expect(mode.state == .armed)
    }

    @Test("A refused photo is explained, the question isn't sent, and an earlier run is still known", arguments: [
        true, false
    ])
    func photoRefused(hadRun: Bool) {
        var mode = Self.machine(.thinking(unsent: nil))
        #expect(mode.handle(.photoRefused(message: "Too hot.", hadRun: hadRun)) == [
            .cancelTimers, .play(.error), .speak("Too hot.")
        ])
        #expect(mode.state == .armed)
        #expect(mode.runInProgress == hadRun)
        #expect(mode.handle(.photoRefused(message: "Late.", hadRun: false)).isEmpty)
    }

    // MARK: A worn state that is wrong (decision 126)

    /// Woken while the glasses said they were off.
    private static func overridden() -> PocketMode {
        var mode = machine(.paused(.glassesOff))
        _ = mode.handle(.wake)
        return mode
    }

    @Test("The wake phrase wins over \"not worn\": the request is taken, and the next one needs no glasses either")
    func wakeWhileOff() {
        var mode = Self.overridden()
        #expect(mode.state == .capturing)
        #expect(mode.handle(.glassesOff).isEmpty, "the same wrong state, said again")
        #expect(Self.send(&mode, Self.question) == .send(request: Self.question, interruptRun: false))
        _ = mode.handle(.firstSentence)
        _ = mode.handle(.replyEnded)
        #expect(mode.state == .followUp)
        #expect(mode.handle(.timeout(.followUp)) == [Self.glassesTimer], "ten minutes from the last turn")
        #expect(mode.handle(.wake) == [.play(.capturing)])
    }

    @Test("Glasses left off with a stuck sensor still stop Pocket mode, ten minutes after the last turn")
    func stuckSensorStops() {
        var mode = Self.overridden()
        _ = mode.handle(.speechEnded(request: Self.question))
        _ = mode.handle(.replyEnded)
        _ = mode.handle(.timeout(.followUp))
        #expect(mode.state == .armed)
        #expect(mode.handle(.timeout(.glassesOff)) == Self.forgotten)
        #expect(mode.state == .off)
    }

    @Test("A wake with nothing after it isn't a turn: the ten minutes go on, and end once it is over")
    func falseWakesDoNotPostponeTheStop() {
        var mode = Self.overridden()
        #expect(mode.handle(.speechEnded(request: "")).isEmpty, "still counting since the wake")
        #expect(mode.handle(.wake) == [.play(.capturing)])
        #expect(mode.handle(.timeout(.glassesOff)).isEmpty, "never into a request")
        #expect(mode.handle(.speechEnded(request: "")) == Self.forgotten)
        #expect(mode.state == .off)
    }

    @Test("A turn that began just before the ten minutes were over starts them again")
    func turnAtTheLimit() {
        var mode = Self.overridden()
        _ = mode.handle(.timeout(.glassesOff))
        _ = mode.handle(.speechEnded(request: Self.question))
        #expect(mode.handle(.replyFailed(message: nil)).last == Self.glassesTimer)
        #expect(mode.state == .armed)
    }

    @Test("A stop command is a turn too")
    func stopCommandIsATurn() {
        var mode = Self.overridden()
        #expect(mode.handle(.speechEnded(request: "stop")) == [.abortRun, Self.glassesTimer])
    }

    @Test("Once the glasses say \"worn\", the count is off, and taking them off pauses again")
    func sensorRecovers() {
        var mode = Self.overridden()
        _ = mode.handle(.speechEnded(request: Self.question))
        _ = mode.handle(.replyEnded)
        #expect(mode.handle(.glassesOn).isEmpty)
        #expect(mode.handle(.timeout(.followUp)).isEmpty)
        #expect(mode.handle(.timeout(.glassesOff)).isEmpty)
        #expect(mode.state == .armed)
        #expect(mode.handle(.glassesOff) == Self.takeOff)
    }

    @Test("A call during a wrong \"not worn\" pauses, and the count starts again after it")
    func callWhileOverridden() {
        var mode = Self.overridden()
        #expect(mode.handle(.interruptionBegan) == Self.pause)
        #expect(mode.handle(.wake).isEmpty, "a call pauses everything")
        #expect(mode.handle(.microphoneReturned) == [.cancelTimers, .play(.listeningAgain), Self.glassesTimer])
        #expect(mode.state == .armed)
    }

    @Test("Stopped and started again, nothing of the wrong state is left")
    func stopForgetsTheOverride() {
        var mode = Self.overridden()
        _ = mode.handle(.stop)
        #expect(mode.handle(.start) == [.startListening, .play(.armed)])
        #expect(mode.handle(.timeout(.glassesOff)).isEmpty)
    }

    @Test("Nothing says it listens again before the microphone is back")
    func resumesOnceTheMicrophoneIsBack() {
        var mode = Self.machine(.paused(.interruption))
        #expect(mode.handle(.interruptionEnded) == [.resumeListening])
        #expect(mode.state == .paused(.interruption))
        #expect(mode.handle(.microphoneReturned) == [.cancelTimers, .play(.listeningAgain)])
        #expect(mode.state == .armed)
    }

    @Test("The microphone refused after a call: off, then re-armed when the app is back on screen")
    func microphoneRefused() {
        var mode = Self.machine(.paused(.interruption))
        _ = mode.handle(.interruptionEnded)
        #expect(mode.handle(.microphoneRefused) == Self.refused)
        #expect(mode.state == .off)
        #expect(mode.handle(.start) == [.startListening, .play(.armed)])
    }

    @Test("Every way to stop or pause plays the stopped cue")
    func neverSilentlyDeaf() {
        for state in Self.states where state != .off {
            for event in Self.events {
                var mode = Self.machine(state)
                let actions = mode.handle(event)
                let stops: Bool
                switch (state, mode.state) {
                case (.paused, .paused): continue
                case (_, .off), (_, .paused): stops = true
                default: stops = false
                }
                let hasCue = actions.contains(.stopListening) || actions.contains(.pauseListening)
                    || actions.contains(.play(.stopped))
                #expect(hasCue == stops, "\(state) + \(event)")
            }
        }
    }

    @Test("A stop word heard while armed, without the wake phrase, does nothing")
    func stopWordWhileArmed() {
        var mode = Self.machine(.armed, running: true)
        #expect(mode.handle(.stopCommand).isEmpty)
        #expect(mode.state == .armed)
        #expect(mode.runInProgress)
    }
}
