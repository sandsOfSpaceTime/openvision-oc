// OpenVision OC - PocketModeController.swift
// Pocket mode: the hands-free voice loop (docs/fork/PLAN.md section 7). OVCore's PocketMode decides;
// this feeds it events from the recognizer, Silero, the player, the clock and the gateway, and
// carries out its actions. Listening (the wake phrase, end of turn, barge-in) is here, and requests
// and replies are in PocketModeController+Turns.swift. Transcripts reach the log only as private.

import Combine
import Foundation
import OVCore

/// Everything Pocket mode needs. The simulator tests replace each part.
@MainActor
struct PocketEnvironment {
    var gateway: GatewayService
    var recognizer: any PocketRecognizer
    var audio: any PocketAudio
    var speaker: any PocketSpeaker
    var clock: any Clock<Duration>
    /// Time on `clock`, from any fixed start.
    var now: @MainActor () -> Duration
    var settings: @MainActor () -> PocketVoiceSettings
    /// Asks for the microphone and speech recognition. Returns what's missing, for the screen.
    var permissionProblem: @MainActor () async -> String?
    var history: GatewayChat.History
    var camera: any PocketCamera
    var surroundings = PocketSurroundings()
    /// Nil asks the gateway.
    var isPaired: (@MainActor () -> Bool)?
}

@MainActor
final class PocketModeController: ObservableObject {
    static let shared = PocketModeController(.live())

    /// Fixed times. The adjustable ones are in PocketVoiceSettings.
    enum Timing {
        /// How long you must talk over a reply to interrupt it.
        static let bargeIn = Duration.milliseconds(600)
        /// Silero works in steps of 256 ms, so it says speech started, or ended, this much late.
        static let speechStartLag = Duration.milliseconds(200)
        static let speechEndLag = Duration.milliseconds(380)
        /// Speech that goes on after a pause this short is still the same speech.
        static let samePhrase = Duration.milliseconds(1_500)
        /// Without Silero, this much time with no new words ends a request.
        static let quietTranscript = Duration.milliseconds(1_600)
        /// The most a word's text trails its sound.
        static let wordLag = Duration.milliseconds(1_500)
        /// Extra time for the final text of a request whose end was heard.
        static let settle = Duration.milliseconds(400)
        /// Words that come after the end of a request was heard get this long to go on.
        static let lateWords = Duration.milliseconds(150)
        /// The wake phrase and then nothing.
        static let noSpeech = Duration.seconds(6)
        /// Noise can keep Silero from hearing the end: with no new words this long, it's over.
        static let stuck = Duration.seconds(4)
        /// Silence that ends an utterance while waiting for the wake phrase.
        static let utterance = Duration.seconds(2)
    }

    /// The recognizer had no results for this many pieces of speech in a row: it may be deaf.
    static let unheardLimit = 3

    /// An utterance this long that hasn't woken anything ends at the next final phrase.
    static let longUtterance = 60

    enum TimerName: Hashable {
        case machine(PocketMode.Timer)
        case endOfTurn, settle, noSpeech, stuck, utterance, sustainedSpeech
        /// The glasses said that they came off a moment ago.
        case comingOff

        /// It has to do with what is being said, so a pause ends it.
        var isAboutSpeech: Bool {
            switch self {
            case .machine, .comingOff: return false
            case .endOfTurn, .settle, .noSpeech, .stuck, .utterance, .sustainedSpeech: return true
            }
        }
    }

    // MARK: State for the screen

    @Published private(set) var state = PocketMode.State.off
    /// True from Start until it listens.
    @Published private(set) var isStarting = false
    @Published var problem: String?
    /// What starting waits for, such as a download.
    @Published private(set) var status: String?
    @Published private(set) var inputName = ""
    @Published private(set) var recognizerName: String?
    /// The request as it is heard, and the reply.
    @Published private(set) var heardText = ""
    @Published var replyText = ""

    // MARK: For Diagnostics

    @Published var timings = TurnTimingLog()
    /// The newest photos.
    @Published var photos: [PhotoRecord] = []
    @Published private(set) var wakes = 0
    @Published private(set) var misses = 0
    @Published private(set) var bargeIns = 0
    /// Why listening last stopped.
    private(set) var lastStop: String?
    /// The last thing Siri or Shortcuts asked for.
    @Published private(set) var lastSiri: String?
    /// What the microphone and the recognizer got while the glasses said "not worn".
    private(set) var whileOff = WornPause()
    private(set) var trace = RecognizerTrace()

    let environment: PocketEnvironment
    private(set) var machine = PocketMode(isConnected: false)
    private(set) var settings = PocketVoiceSettings()
    private var matcher = WakePhraseMatcher()
    var echoGuard = EchoGuard(phrase: PocketVoiceSettings.defaultWakePhrase)

    // Listening.
    private var transcript = UtteranceTranscript()
    private var isSpeechOn = false
    /// Speech over a reply, or in Follow-up, has gone on long enough to count.
    private var isSpeechSustained = false
    /// Words of the utterance that came before the speech being followed.
    private var mark = 0
    /// Where `mark` goes when Silero hears speech over a reply.
    private var speechMark = SpeechMark()
    /// When the speech that is going on, or paused a moment ago, began.
    private var speechBegan = Duration.zero
    /// The request interrupted a reply: words of the reply that the microphone picked up aren't in it.
    private var isInterruption = false
    /// Times Silero heard speech since the recognizer last had words.
    private var unheard = 0
    /// The request comes after the wake phrase, not after `mark`.
    private var isAfterWake = false
    private var request = ""
    /// What the request was, if the recognizer takes all of it back.
    private var withdrawn = WithdrawnRequest()
    private var isSettling = false
    private var lastSpeechEnd = Duration.zero
    private var lastWords = Duration.zero

    // Requests (PocketModeController+Turns.swift).
    var turns: [VoiceTurn] = []
    /// The newest request, until its reply was heard or it was stopped.
    var currentTurn: String?
    var stoppedTurns: Set<String> = []
    /// When you stopped talking, for the request being sent.
    var endOfSpeech = Duration.zero
    /// The photo a request waits for, until the request is sent.
    var photoTask: Task<Void, Never>?

    private var timers: [TimerName: Task<Void, Never>] = [:]
    private var startTask: Task<Void, Never>?
    private var stopReason: StopReason?
    /// Starts, or tries the microphone again, when the app is next on screen.
    private var startsOnScreen = false
    /// The app was opened since it was launched.
    private var hasOpened = false
    private var worn = WornState()
    private var batteryWarning = GlassesBatteryWarning()
    private var subscriptions: Set<AnyCancellable> = []

    init(_ environment: PocketEnvironment) {
        self.environment = environment
        environment.recognizer.onPiece = { [weak self] in self?.heard($0) }
        environment.recognizer.onFailure = { [weak self] in self?.recognizerFailed() }
        environment.recognizer.onChange = { [weak self] in self?.recognizerChanged(to: $0) }
        environment.recognizer.isQuiet = { [weak self] in
            self.map { $0.state == .armed && !$0.isSpeechOn && $0.transcript.text.isEmpty } ?? false
        }
        environment.speaker.onStart = { [weak self] in self?.sentenceStarted($0) }
        environment.speaker.onProgress = { [weak self] timeline, position in
            guard let self else { return }
            self.echoGuard.played(timeline, position: position, at: self.now)
        }
        environment.speaker.onIdle = { [weak self] in self?.speakerIsIdle() }
        environment.audio.events = PocketAudioEvents(
            speechStarted: { [weak self] in self?.speechStarted() },
            speechEnded: { [weak self] in self?.speechEnded() },
            inputChanged: { [weak self] in self?.inputChanged() },
            glassesLost: { [weak self] in self?.handle(.microphoneMoved) },
            playbackLost: { [weak self] in self?.environment.speaker.restart() },
            interruptionBegan: { [weak self] in self?.handle(.interruptionBegan) },
            interruptionEnded: { [weak self] in self?.handle(.interruptionEnded) },
            failed: { [weak self] in self?.handle(.microphoneRefused) },
            isQuiet: { [weak self] in self.map { $0.state == .armed && !$0.isSpeechOn } ?? true }
        )
        environment.gateway.replies
            .sink { [weak self] in self?.receive($0) }
            .store(in: &subscriptions)
        environment.gateway.$connectionState
            .removeDuplicates()
            .sink { [weak self] in self?.connectionChanged(to: $0) }
            .store(in: &subscriptions)
        environment.surroundings.glasses
            .sink { [weak self] in self?.glassesChanged($0) }
            .store(in: &subscriptions)
        environment.surroundings.cameOnScreen
            .sink { [weak self] in self?.cameOnScreen() }
            .store(in: &subscriptions)
    }

    var isRunning: Bool { isStarting || state != .off }

    private var isPaired: Bool { environment.isPaired?() ?? environment.gateway.isPaired }

    var now: Duration { environment.now() }

    // MARK: - Start and stop

    /// Starts listening, with the app on screen.
    func start() {
        guard !isRunning else { return }
        startsOnScreen = false
        environment.surroundings.clearResumeNotification()
        problem = nil
        heardText = ""
        replyText = ""
        guard isPaired else {
            needsPairing()
            return
        }
        isStarting = true
        OCLog.info(.voice, "Pocket mode is starting")
        startTask = Task { await self.begin() }
    }

    /// Starts now, or as soon as the app is on screen: iOS opens a microphone only there. For Siri,
    /// Shortcuts and the notification.
    func startOnScreen() {
        if environment.surroundings.isOnScreen() {
            cameOnScreen(wantsStart: true)
        } else {
            startsOnScreen = true
        }
    }

    /// What Siri or Shortcuts can ask for.
    enum SiriCommand: String {
        case start, stop
    }

    /// Goes on record first: on 30 December 2026 Siri opened the app, nothing listened, and nothing said
    /// whether the command had come (docs/fork/DECISIONS.md 135).
    func siriAsked(to command: SiriCommand) {
        let isOnScreen = environment.surroundings.isOnScreen()
        let asked = "\(command.rawValue), with the app \(isOnScreen ? "on" : "off") screen"
        lastSiri = asked
        OCLog.info(.voice, "Siri or Shortcuts: \(asked, privacy: .public)")
        switch command {
        case .start: startOnScreen()
        case .stop: stop(.siri)
        }
    }

    /// The app's screen appeared. With the setting on, the first time after a launch starts Pocket mode:
    /// then "start OpenVision" works even when Siri only opens the app.
    func appOpened() {
        guard !hasOpened else { return }
        hasOpened = true
        guard environment.settings().startsWhenOpened, isPaired else { return }
        OCLog.info(.voice, "The app was opened: Pocket mode starts, as the setting says")
        startOnScreen()
    }

    private func cameOnScreen(wantsStart: Bool = false) {
        if wantsStart || startsOnScreen {
            startsOnScreen = false
            start()
        }
        // iOS doesn't always say that an interruption ended.
        if case .paused(let reasons) = state, reasons.contains(.interruption) {
            handle(.interruptionEnded)
        }
    }

    /// Why it stops, when it doesn't stop by itself.
    enum StopReason: String {
        case button = "the Stop button"
        case meetingNotes = "meeting notes start"
        case notPaired = "not paired any more"
        case recognizer = "speech recognition ended"
        case siri = "Siri or Shortcuts"
        case forget = "everything is being deleted"
    }

    func stop(_ reason: StopReason) {
        startsOnScreen = false
        guard isRunning else { return }
        startTask?.cancel()
        startTask = nil
        if isStarting {
            OCLog.info(.voice, "Pocket mode stops before it listened: \(reason.rawValue, privacy: .public)")
            tearDown()
        }
        stopReason = reason
        handle(.stop)
        stopReason = nil
    }

    /// Returns once the microphone is free for someone else.
    func microphoneReleased() async {
        await environment.audio.released()
    }

    /// Before everything the app keeps is deleted.
    func forget() {
        stop(.forget)
        environment.surroundings.clearResumeNotification()
        lastStop = nil
        lastSiri = nil
        whileOff = WornPause()
        turns = []
        stoppedTurns = []
        heardText = ""
        replyText = ""
        timings = TurnTimingLog()
        photos = []
        trace = RecognizerTrace()
    }

    private func begin() async {
        settings = environment.settings()
        let phrase = settings.activeWakePhrase
        matcher = WakePhraseMatcher(phrase: phrase)
        echoGuard = EchoGuard(phrase: phrase)
        transcript = UtteranceTranscript()
        clearUtterance()
        isSpeechOn = false
        unheard = 0
        whileOff = WornPause()
        wakes = 0
        misses = 0
        bargeIns = 0
        do {
            if let missing = await environment.permissionProblem() {
                throw StartProblem(message: missing)
            }
            try Task.checkCancellation()
            // From here the connection stays open with the screen locked (decision 84).
            environment.gateway.isVoiceSessionActive = true
            environment.gateway.start()
            environment.speaker.prepare()
            let recognizer = try await environment.recognizer.start(
                settings.recognizer, phrases: settings.phrases, onStatus: { [weak self] in self?.status = $0 }
            )
            try Task.checkCancellation()
            recognizerName = recognizer.name
            let feed = environment.recognizer.feed, meter = whileOff.meter
            try await environment.audio.start { buffer in
                meter.hear(buffer)
                feed(buffer)
            }
            try Task.checkCancellation()
        } catch {
            guard !Task.isCancelled else { return }
            OCLog.error(.voice, "Pocket mode didn't start: \(error: error)")
            tearDown()
            problem = error.localizedDescription
            environment.audio.play(.error)
            return
        }
        isStarting = false
        inputChanged()
        machine = PocketMode(
            settings: settings.timers, isConnected: environment.gateway.connectionState == .connected
        )
        OCLog.info(.voice, "Pocket mode started")
        OCLog.count(.pocketModeStarts)
        handle(.start)
        environment.surroundings.askToNotify()
    }

    private struct StartProblem: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private func tearDown(playing cue: Earcon? = nil) {
        isStarting = false
        status = nil
        cancelAllTimers()
        environment.audio.stop(playing: cue)
        environment.recognizer.stop()
        environment.gateway.isVoiceSessionActive = false
        Task { await environment.camera.release() }
        recognizerName = nil
        inputName = ""
    }

    private func needsPairing() {
        problem = "Not paired. Pair this phone in Settings, AI Backend, OpenClaw Settings."
        environment.audio.play(.pairingNeeded)
        OCLog.info(.voice, "Pocket mode needs pairing")
    }

    private func recognizerFailed() {
        guard state != .off else { return }
        stop(.recognizer)
        problem = RecognizerError.notOnDevice.localizedDescription
    }

    private func connectionChanged(to connection: AIConnectionState) {
        guard state != .off else { return }
        switch connection {
        case .connected:
            if !machine.isConnected { handle(.connectionRestored) }
        case .failed, .disconnected:
            if machine.isConnected { handle(.connectionLost) }
            if !isPaired {
                stop(.notPaired)
                needsPairing()
            }
        case .connecting, .reconnecting, .suspended:
            if machine.isConnected { handle(.connectionLost) }
        }
    }

    private func inputChanged() {
        inputName = environment.audio.inputName
    }

}

// MARK: - The state machine

extension PocketModeController {
    func handle(_ event: PocketMode.Event) {
        let old = machine.state
        let actions = machine.handle(event)
        let new = machine.state
        if new != old {
            state = new
            OCLog.info(.voice, "Pocket mode: \(new.logName, privacy: .public)")
            noteStop(from: old, to: new, event)
            noteWorn(from: old, to: new)
            entered(new)
        }
        for action in actions {
            perform(action)
        }
        if new == .armed { warnAboutBattery() }
    }

    /// Never silently deaf: every stop and pause has its sound, a line in the log and a count.
    private func noteStop(from old: PocketMode.State, to new: PocketMode.State, _ event: PocketMode.Event) {
        guard new == .off || (old.isListening && !new.isListening) else { return }
        let why = stopReason?.rawValue ?? event.stopReason
        lastStop = why
        OCLog.info(.voice, "Listening stopped: \(why, privacy: .public)")
        OCLog.count(.listeningStops)
    }

    /// Whether anything reached the app while the glasses said "not worn" (docs/fork/DECISIONS.md 126).
    private func noteWorn(from old: PocketMode.State, to new: PocketMode.State) {
        if !old.isWithoutGlasses, new.isWithoutGlasses {
            whileOff.begin(at: now)
        } else if old.isWithoutGlasses, !new.isWithoutGlasses {
            whileOff.end(at: now)
            if let summary = whileOff.summary(at: now) { OCLog.info(.glasses, "\(summary, privacy: .public)") }
        }
    }

    private func entered(_ state: PocketMode.State) {
        if !state.isThinking { cancelPhoto() }
        switch state {
        case .capturing:
            cancel(.utterance)
            cancel(.sustainedSpeech)
            isSpeechSustained = false
            withdrawn = WithdrawnRequest()
            startTimer(.noSpeech, Timing.noSpeech) { $0.capturedNothing() }
        case .thinking, .armed:
            endUtterance()
        case .followUp:
            // The utterance goes on: you may have begun to speak already, and every word that comes
            // from now on is yours. When Silero heard you begin, `mark` is there.
            if !isSpeechOn, !hasJustPaused { mark = transcript.wordCount }
            isAfterWake = false
            isInterruption = false
            request = ""
        case .speaking:
            isAfterWake = false
            if isSpeechOn {
                // You began while it was still thinking.
                mark = speechMark.words(before: speechBegan)
                followSpeech()
            } else {
                mark = transcript.wordCount
                speechMark.reset(to: mark)
            }
        case .off, .paused:
            // The state machine looks after its own.
            for timer in timers.keys where timer.isAboutSpeech { cancel(timer) }
            isSpeechOn = false
            isSpeechSustained = false
            // What was said before a pause has nothing to do with what comes after it.
            if state == .off { clearUtterance() } else { endUtterance() }
        }
    }

    private func perform(_ action: PocketMode.Action) {
        switch action {
        case .startListening:
            break // `begin` did, so that it could say why when it can't.
        case .pauseListening:
            environment.surroundings.needsTime(true)
            environment.audio.pause(playing: .stopped)
        case .resumeListening:
            environment.surroundings.needsTime(true)
            environment.audio.resume { [weak self] isBack in
                self?.environment.surroundings.needsTime(false)
                self?.handle(isBack ? .microphoneReturned : .microphoneRefused)
            }
        case .stopListening:
            tearDown(playing: .stopped)
            environment.surroundings.needsTime(false)
            // Meeting notes write their own summary, and nothing may be written while all is deleted.
            if stopReason != .meetingNotes, stopReason != .forget { environment.surroundings.didStop() }
        case .play(let cue):
            if cue == .listeningAgain { environment.surroundings.clearResumeNotification() }
            if let earcon = Earcon(cue) {
                environment.audio.play(earcon)
            } else {
                environment.speaker.speak("Listening again.")
            }
        case let .send(request, interruptRun):
            send(request, interrupt: interruptRun)
        case .abortRun:
            abortRun()
        case .stopPlayback:
            environment.speaker.stop()
            echoGuard.ended(at: now)
        case .speakError(let message):
            environment.speaker.speak(VoiceReply.spokenFailure(message))
        case .speak(let message):
            environment.speaker.speak(message)
        case let .startTimer(timer, delay):
            startTimer(.machine(timer), delay) { $0.timedOut(timer) }
        case .cancelTimers:
            for timer in PocketMode.Timer.allCases {
                cancel(.machine(timer))
            }
        case .postResumeNotification:
            if state == .off { problem = "Listening stopped. Tap Start to listen again." }
            environment.surroundings.postResumeNotification()
        case .logMicrophoneRefused:
            startsOnScreen = !environment.surroundings.isOnScreen()
            OCLog.error(.audio, "iOS didn't give the microphone back")
        }
    }

    private func timedOut(_ timer: PocketMode.Timer) {
        // You had started to speak just before the window closed.
        if timer == .followUp, isSpeechOn, environment.audio.isVoiceProcessingOn {
            handle(.speechStarted)
        } else {
            handle(.timeout(timer))
        }
    }
}

// MARK: - Timers

extension PocketModeController {
    private func startTimer(
        _ name: TimerName, _ delay: Duration, _ action: @escaping @MainActor (PocketModeController) -> Void
    ) {
        timers[name]?.cancel()
        let clock = environment.clock
        timers[name] = Task { [weak self] in
            try? await clock.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.timers[name] = nil
            action(self)
        }
    }

    private func cancel(_ name: TimerName) {
        timers.removeValue(forKey: name)?.cancel()
    }

    /// Not the glasses': they can come off while Pocket mode is off.
    private func cancelAllTimers() {
        for timer in timers.keys where timer != .comingOff { cancel(timer) }
    }
}

// MARK: - The glasses

extension PocketModeController {
    /// Taking the glasses off pauses, if they are the microphone: on the phone's own it goes on.
    private func glassesChanged(_ reading: GlassesReading) {
        batteryWarning.update(reading.battery)
        if let isWorn = reading.isWorn {
            switch worn.update(isWorn: isWorn) {
            case .none: break
            case .wait: startTimer(.comingOff, WornState.settle) { $0.glassesCameOff() }
            case .ignored:
                cancel(.comingOff)
                OCLog.info(.glasses, "A short \"not worn\" was ignored")
            case .putOn: handle(.glassesOn)
            }
        }
        if state == .armed { warnAboutBattery() }
    }

    private func glassesCameOff() {
        guard worn.settled(), environment.audio.usesGlasses else { return }
        handle(.glassesOff)
    }

    /// Once, and never into a reply.
    private func warnAboutBattery() {
        guard let level = batteryWarning.due else { return }
        batteryWarning.said()
        OCLog.info(.glasses, "Said that the glasses' battery is low")
        environment.speaker.speak("Your glasses' battery is at \(level) percent.")
    }
}

extension PocketMode.Event {
    /// Why listening stopped, when the app didn't ask for it.
    fileprivate var stopReason: String {
        switch self {
        case .interruptionBegan: return "an interruption"
        case .glassesOff: return "the glasses came off"
        case .timeout(.glassesOff): return "the glasses stayed off"
        case .microphoneRefused: return "the microphone didn't come back"
        default: return "it was stopped"
        }
    }
}

// MARK: - Listening

extension PocketModeController {
    /// The recognizer heard something, or revised what it heard.
    private func heard(_ piece: UtteranceTranscript.Piece) {
        if state == .paused(.glassesOff) { heardWhileOff(piece) }
        guard state.isListening else { return }
        unheard = 0
        trace.add(piece, state: state.logName)
        let hasChanged = transcript.add(piece)
        if hasChanged {
            lastWords = now
            speechMark.heard(transcript.wordCount, at: now)
            follow(transcript.text)
        }
        if state == .capturing, isSettling, transcript.isSettled {
            finishRequest()
        } else if piece.isFinal, state.isThinking {
            // The final text can be the same as before.
            checkStop()
        } else if piece.isFinal, state == .armed, transcript.wordCount > Self.longUtterance {
            endUtterance()
        }
    }

    /// With the glasses off, only the wake phrase counts, and it means that they are worn (decision 126).
    /// Nothing else of what is heard is followed, logged or shown.
    private func heardWhileOff(_ piece: UtteranceTranscript.Piece) {
        unheard = 0
        whileOff.results += 1
        guard transcript.add(piece) else { return }
        lastWords = now
        if case .wake(let words) = matcher.update(transcript.text, isFinal: false, at: now) {
            OCLog.info(.glasses, "The wake phrase came while the glasses said \"not worn\": their sensor was wrong")
            OCLog.count(.wrongWornStates)
            woke(words)
            capture()
        } else if piece.isFinal, transcript.wordCount > Self.longUtterance {
            endUtterance()
        } else if !isSpeechOn {
            endUtteranceSoon()
        }
    }

    private func woke(_ words: String) {
        wakes = matcher.hits
        OCLog.count(.wakes)
        isAfterWake = true
        request = words
        handle(.wake)
        if !isSpeechOn { environment.recognizer.finalize() }
    }

    private func follow(_ text: String) {
        OCLog.debug(.voice, "Heard: \(text, privacy: .private)")
        // A reply that says the wake phrase must not wake the app.
        let isOwnVoice = state != .capturing && echoGuard.isSpeakingWakePhrase(at: now)
        let isCapturing = state == .capturing
        switch matcher.update(
            text, isFinal: false, at: now, ignoresWake: isOwnVoice, isCapturing: isCapturing
        ) {
        case .wake(let words) where isCapturing:
            // Said again: the request goes on without it (decision 125). With no words yet, `capture` waits
            // for them from now.
            wakes = matcher.hits
            OCLog.count(.wakes)
            if isAfterWake { request = words }
            cancel(.noSpeech)
        case .wake(let words):
            woke(words)
        case .request(let words):
            if isAfterWake { request = words }
        case nil:
            break
        }
        switch state {
        case .capturing: capture()
        case .speaking: checkBargeIn()
        case .followUp: checkFollowUp()
        case .thinking:
            if !isSpeechOn { endUtteranceSoon() }
            checkStop()
        default:
            if !isSpeechOn { endUtteranceSoon() }
        }
    }

    /// Silero heard speech start.
    private func speechStarted() {
        if state == .paused(.glassesOff) {
            isSpeechOn = true
            cancel(.utterance)
            whileOff.speech += 1
            checkUnheard()
        }
        guard state.isListening else { return }
        isSpeechOn = true
        isSettling = false
        for timer in [TimerName.endOfTurn, .settle, .utterance] {
            cancel(timer)
        }
        let start = now - Timing.speechStartLag
        if start - lastSpeechEnd > Timing.samePhrase {
            speechBegan = start
            // The recognizer can have had the first words already.
            if state == .speaking { mark = speechMark.words(before: start) }
        }
        if state == .speaking || state == .followUp { followSpeech() }
        checkUnheard()
    }

    private func checkUnheard() {
        unheard += 1
        guard unheard > Self.unheardLimit else { return }
        unheard = 0
        environment.recognizer.speechWentUnheard()
    }

    /// Another recognizer took over, in a quiet moment or because the last one ended.
    private func recognizerChanged(to candidate: RecognizerPlan.Candidate) {
        guard isRunning else { return }
        recognizerName = candidate.name
        if state == .armed { endUtterance() }
    }

    private func followSpeech() {
        isSpeechSustained = false
        startTimer(.sustainedSpeech, Timing.bargeIn - Timing.speechStartLag) { controller in
            controller.isSpeechSustained = true
            if controller.state == .speaking {
                controller.checkBargeIn()
            } else {
                controller.checkFollowUp()
            }
        }
    }

    /// Silero heard speech end, a moment ago.
    private func speechEnded() {
        if state == .paused(.glassesOff) {
            isSpeechOn = false
            endUtteranceSoon()
        }
        guard state.isListening else { return }
        isSpeechOn = false
        isSpeechSustained = false
        lastSpeechEnd = now - Timing.speechEndLag
        cancel(.sustainedSpeech)
        switch state {
        case .capturing:
            environment.recognizer.finalize()
            endOfTurnSoon()
        case .speaking: checkBargeIn()
        case .followUp: break
        case .thinking:
            endUtteranceSoon()
            if StopCommand.isStopCommand(saidOverReply) { environment.recognizer.finalize() }
            checkStop()
        default: endUtteranceSoon()
        }
    }

    // MARK: Stop

    /// "Stop" on its own while you wait for an answer cancels it, also the photo it needs. The app's own
    /// "Taking a photo" before it doesn't count (docs/fork/DECISIONS.md 134). Other words do nothing.
    private func checkStop() {
        guard state.isThinking, !isSpeechOn, StopCommand.isStopCommand(saidOverReply) else {
            cancel(.settle)
            return
        }
        if transcript.isSettled {
            handle(.stopCommand)
        } else if timers[.settle] == nil {
            // It can still become "stop the timer".
            startTimer(.settle, Timing.settle) { controller in
                guard controller.state.isThinking else { return }
                controller.handle(.stopCommand)
            }
        }
    }

    // MARK: Barge-in and follow-up

    /// What was said since the speech being followed began.
    private enum Overheard {
        case nothing, echo, words(String)
    }

    /// Speech ended a moment ago, and could go on. Without voice processing it could be the reply's own.
    private var hasJustPaused: Bool {
        environment.audio.isVoiceProcessingOn && now - lastSpeechEnd < Timing.samePhrase
    }

    /// Everything since you began to speak over the reply, without the words before your first one that
    /// were being played when they were heard (docs/fork/DECISIONS.md 119).
    private var saidOverReply: String {
        let text = transcript.text(afterWords: mark)
        return transcript.text(
            afterWords: mark + echoGuard.leadingEcho(in: text, heardAt: speechMark.times(after: mark))
        )
    }

    private func overheard() -> Overheard {
        let text = transcript.text(afterWords: mark)
        guard SpokenRequest.hasWords(text) else { return .nothing }
        if state == .speaking {
            // Words the reply has too don't interrupt it, but they stay: they can be the start of yours.
            guard !echoGuard.isEcho(text, heardAt: speechMark.times(after: mark)) else { return .echo }
            let own = saidOverReply
            return SpokenRequest.hasWords(own) ? .words(own) : .echo
        }
        guard echoGuard.isEcho(text, at: now) else { return .words(text) }
        if !environment.audio.isVoiceProcessingOn { mark = transcript.wordCount }
        return .echo
    }

    private func checkBargeIn() {
        guard state == .speaking else { return }
        switch overheard() {
        case .echo:
            return
        case .nothing:
            // Waiting for the recognizer would stop the reply too late. Without voice processing the
            // speech could be the reply itself, so only words count then.
            guard isSpeechSustained, environment.audio.isVoiceProcessingOn else { return }
        case .words(let text):
            if !isSpeechOn, StopCommand.isStopCommand(text) {
                handle(.stopCommand)
                return
            }
            // Without Silero, two words of your own stand in for 600 ms.
            let isLong = environment.audio.detectsSpeech ? isSpeechSustained : text.split(separator: " ").count > 1
            guard isLong else { return }
        }
        bargeIns += 1
        OCLog.count(.bargeIns)
        isAfterWake = false
        isInterruption = true
        handle(.bargeIn)
        capture()
    }

    private func checkFollowUp() {
        guard state == .followUp else { return }
        switch overheard() {
        case .echo: return
        case .nothing:
            guard isSpeechSustained, environment.audio.isVoiceProcessingOn else { return }
        case .words: break
        }
        isAfterWake = false
        handle(.speechStarted)
        capture()
    }

    // MARK: The request

    /// Takes the request as heard so far, and plans its end.
    private func capture() {
        guard state == .capturing else { return }
        var heard = request
        if !isAfterWake {
            heard = matcher.withoutPhrase(transcript.text(afterWords: mark))
            request = isInterruption ? matcher.withoutPhrase(saidOverReply) : heard
        }
        if !SpokenRequest.hasWords(request) { request = "" }
        // Words after the wake phrase never went through the echo check.
        withdrawn.update(request, heard: heard, heardAt: isAfterWake ? [] : speechMark.times(after: mark))
        heardText = request
        if request.isEmpty {
            // Its words were taken back: wait for new ones, as after the wake phrase.
            cancel(.stuck)
            if timers[.noSpeech] == nil {
                startTimer(.noSpeech, Timing.noSpeech) { $0.capturedNothing() }
            }
        } else {
            cancel(.noSpeech)
            startTimer(.stuck, Timing.stuck) { controller in
                controller.lastSpeechEnd = controller.lastWords
                controller.finishRequest()
            }
        }
        if !isSpeechOn { endOfTurnSoon() }
    }

    /// Plans the end of the request: after the grace period, counted from the last sound.
    private func endOfTurnSoon() {
        // Words follow the end of speech by a second or so. When they come much later, Silero missed them.
        let sinceEnd = now - lastSpeechEnd
        guard environment.audio.detectsSpeech, sinceEnd < .seconds(settings.gracePeriod) + Timing.wordLag else {
            startTimer(.endOfTurn, max(Timing.quietTranscript, .seconds(settings.gracePeriod))) { controller in
                controller.lastSpeechEnd = controller.lastWords
                controller.endOfTurn()
            }
            return
        }
        let end = lastSpeechEnd + .seconds(settings.gracePeriod)
        startTimer(.endOfTurn, max(end - now, Timing.lateWords)) { $0.endOfTurn() }
    }

    private func endOfTurn() {
        // Only the wake phrase so far: `noSpeech` ends it.
        guard state == .capturing, !request.isEmpty else { return }
        if transcript.isSettled {
            finishRequest()
        } else {
            isSettling = true
            startTimer(.settle, Timing.settle) { $0.finishRequest() }
        }
    }

    private func finishRequest() {
        // Never an empty one: `noSpeech` ends that.
        guard state == .capturing, !request.isEmpty else { return }
        let text = request
        heardText = text
        endOfSpeech = min(lastSpeechEnd, now)
        OCLog.info(.voice, "Request: \(text, privacy: .private), \(text.count) characters")
        handle(.speechEnded(request: text))
    }

    private func capturedNothing() {
        guard state == .capturing else { return }
        // The recognizer took back what it had heard: it was said all the same (decision 125).
        if let words = withdrawn.request(isEcho: { echoGuard.isEcho($0, heardAt: $1) }) {
            OCLog.info(.voice, "The recognizer took the request back: its last words are sent")
            request = words
            finishRequest()
            return
        }
        OCLog.info(.voice, "Nothing was said after the wake phrase")
        handle(.speechEnded(request: ""))
    }

    // MARK: Utterances

    private func endUtteranceSoon() {
        startTimer(.utterance, Timing.utterance) { $0.endUtterance() }
    }

    /// The next words start a new utterance.
    private func endUtterance() {
        _ = matcher.update(transcript.text, isFinal: true, at: now, ignoresWake: true)
        misses = matcher.misses
        let start = environment.recognizer.startUtterance()
        transcript.startNew(at: start.position, task: start.task)
        clearUtterance()
    }

    private func clearUtterance() {
        for timer in [TimerName.endOfTurn, .settle, .noSpeech, .stuck, .utterance] {
            cancel(timer)
        }
        mark = 0
        speechMark.reset(to: 0)
        isAfterWake = false
        isInterruption = false
        isSettling = false
        request = ""
    }
}
