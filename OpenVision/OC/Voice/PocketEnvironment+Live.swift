// OpenVision OC - PocketEnvironment+Live.swift
// Pocket mode's real microphone, recognizer, voice and clock.

import AVFoundation
import OVCore
import Speech

extension PocketEnvironment {
    static func live() -> PocketEnvironment {
        #if DEBUG
        if let silent = silentForUITests() { return silent }
        #endif
        let clock = ContinuousClock()
        let launch = clock.now
        let audio = VoiceAudio.live(clock: clock, now: { launch.duration(to: clock.now) }) {
            SettingsManager.shared.settings.pocketVoice.usesUpstreamAudioOptions
        }
        return PocketEnvironment(
            gateway: .shared,
            recognizer: OnDeviceRecognizer.live(),
            audio: audio,
            speaker: SentenceSpeaker(output: audio, renderer: AppleSpeechRenderer()) {
                let picked = SettingsManager.shared.settings.selectedVoiceIdentifier
                let voice = AppleSpeechRenderer.bestVoice(picked: picked)
                let quality = voice?.quality.rawValue ?? 0
                OCLog.info(.voice, "Voice: \(voice?.language ?? "none", privacy: .public), quality \(quality)")
                return voice?.identifier
            },
            clock: clock,
            now: { launch.duration(to: clock.now) },
            settings: { SettingsManager.shared.settings.pocketVoice },
            permissionProblem: missingPermission,
            history: GatewayChat.History(
                addQuestion: { ConversationManager.shared.addUserMessage($0) },
                addReply: { ConversationManager.shared.addAssistantMessage($0) }
            ),
            camera: PhotoCapture.shared,
            surroundings: .live()
        )
    }

    private static func missingPermission() async -> String? {
        guard await AVAudioApplication.requestRecordPermission() else {
            return "Pocket mode needs the microphone. Allow it in iOS Settings, OpenVision OC."
        }
        guard await speechPermission() == .authorized else {
            return "Pocket mode needs speech recognition. Allow it in iOS Settings, OpenVision OC."
        }
        return nil
    }

    /// Not on the main actor: iOS answers on another thread.
    private nonisolated static func speechPermission() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
    }
}
