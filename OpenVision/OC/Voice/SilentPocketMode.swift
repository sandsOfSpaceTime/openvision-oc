// OpenVision OC - SilentPocketMode.swift
// Debug builds only: with --silent-pocket-mode, the UI tests start Pocket mode in the simulator, which
// has neither a paired gateway nor a microphone worth hearing. Everything else is the real thing, the
// mock glasses' worn state included.

#if DEBUG
import AVFoundation
import OVCore

extension PocketEnvironment {
    static let silentArgument = "--silent-pocket-mode"

    static func silentForUITests() -> PocketEnvironment? {
        guard ProcessInfo.processInfo.arguments.contains(silentArgument) else { return nil }
        let clock = ContinuousClock()
        let launch = clock.now
        var surroundings = PocketSurroundings.live()
        // No system alert over the screen being tested.
        surroundings.askToNotify = {}
        return PocketEnvironment(
            gateway: .shared,
            recognizer: SilentRecognizer(),
            audio: SilentAudio(),
            speaker: SilentSpeaker(),
            clock: clock,
            now: { launch.duration(to: clock.now) },
            settings: { PocketVoiceSettings() },
            permissionProblem: { nil },
            history: GatewayChat.History(addQuestion: { _ in }, addReply: { _ in }),
            surroundings: surroundings,
            isPaired: { true }
        )
    }
}

@MainActor
private final class SilentRecognizer: PocketRecognizer {
    var onPiece: (@MainActor (UtteranceTranscript.Piece) -> Void)?
    var onFailure: (@MainActor () -> Void)?
    var feed: @Sendable (AVAudioPCMBuffer) -> Void { { _ in } }
    var onChange: (@MainActor (RecognizerPlan.Candidate) -> Void)?
    var isQuiet: @MainActor () -> Bool = { false }

    func start(
        _ preference: RecognizerPlan.Preference, phrases: [String], onStatus: @escaping @MainActor (String?) -> Void
    ) async throws -> RecognizerPlan.Candidate {
        .init(engine: .speechTranscriber, locale: "en_IN")
    }

    func finalize() {}
    func startUtterance() -> UtteranceStart { UtteranceStart(position: .zero, task: nil) }
    func speechWentUnheard() {}
    func stop() {}
}

@MainActor
private final class SilentAudio: PocketAudio {
    var isVoiceProcessingOn: Bool { true }
    var inputName: String { "Mock glasses" }
    var usesGlasses: Bool { true }
    var isMuted = false
    var detectsSpeech: Bool { true }
    var events = PocketAudioEvents()

    func start(feed: @escaping @Sendable (AVAudioPCMBuffer) -> Void) async throws {}
    func pause(playing cue: Earcon?) {}
    func resume(whenDone: @escaping @MainActor (_ isBack: Bool) -> Void) {
        Task { whenDone(true) }
    }
    func stop(playing cue: Earcon?) {}
    func released() async {}
    func play(_ earcon: Earcon) {}
}

@MainActor
private final class SilentSpeaker: PocketSpeaker {
    var onStart: (@MainActor (String) -> Void)?
    var onProgress: (@MainActor (SpeechTimeline, Duration) -> Void)?
    var onIdle: (@MainActor () -> Void)?
    var isIdle: Bool { true }

    func prepare() {}
    func speak(_ sentence: String) {}
    func stop() {}
    func restart() {}
}
#endif
