// OpenVision OC - PocketAudioSession+Live.swift
// The real audio session: playAndRecord and voiceChat, with the glasses as input when they're connected
// (docs/fork/PLAN.md section 7). Upstream (AudioSessionManager.configureVoiceChat) always asks for the
// phone's speaker by default. Here that is asked for only without a hands-free microphone, because iOS
// seemed to answer each start of voice processing with it and moved the route off the glasses for a
// moment. A switch in Settings, Voice Control puts that option back (docs/fork/DECISIONS.md 121). Upstream
// also lowers other apps for as long as the session is on; here only voice processing does, while somebody
// speaks (OtherAudio in VoiceEngine.swift; docs/fork/DECISIONS.md 132).

import AVFoundation
import OVCore

extension PocketAudioSession {
    static func live() -> PocketAudioSession {
        let options = LiveOptions()
        return PocketAudioSession(
            activate: { withUpstreamOptions in
                options.usesUpstreams = withUpstreamOptions
                try options.apply(always: true)
                try AVAudioSession.sharedInstance().setActive(true)
                // The glasses may be offered only now.
                try options.apply()
                preferGlassesInput()
            },
            deactivate: {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            },
            preferGlasses: {
                // Before an engine is built on the phone, so that it never plays in the earpiece.
                try? options.apply()
                preferGlassesInput()
            },
            devices: {
                let route = AVAudioSession.sharedInstance().currentRoute
                return .init(input: route.inputs.first?.uid, output: route.outputs.first?.uid)
            },
            inputName: { AVAudioSession.sharedInstance().currentRoute.inputs.first?.portName ?? "No microphone" },
            isHandsFree: { AVAudioSession.sharedInstance().currentRoute.inputs.first?.portType == .bluetoothHFP },
            isPrivate: {
                let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
                return areHeadsets(outputs.map { (type: $0.portType, name: $0.portName) })
            }
        )
    }

    /// Whether only the person wearing them hears `outputs` (docs/fork/DECISIONS.md 136). Music over Bluetooth
    /// can go to a loudspeaker, so there only the glasses' names count. A car kit or a loudspeaker for
    /// calls says it is hands-free, as a headset does, and can't be told from one.
    static func areHeadsets(_ outputs: [(type: AVAudioSession.Port, name: String)]) -> Bool {
        !outputs.isEmpty && outputs.allSatisfy { output in
            switch output.type {
            case .bluetoothHFP, .bluetoothLE, .headphones: return true
            case .bluetoothA2DP: return isGlasses(output.name)
            default: return false
            }
        }
    }

    private static func isGlasses(_ name: String) -> Bool {
        ["ray-ban", "meta", "oakley"].contains { name.localizedCaseInsensitiveContains($0) }
    }

    static func options(hasHandsFree: Bool, usesUpstreams: Bool) -> AVAudioSession.CategoryOptions {
        let options: AVAudioSession.CategoryOptions = [.allowBluetoothHFP, .allowBluetoothA2DP, .mixWithOthers]
        return hasHandsFree && !usesUpstreams ? options : options.union(.defaultToSpeaker)
    }

    /// Used only on the engine's queue.
    private final class LiveOptions: @unchecked Sendable {
        var usesUpstreams = false
        /// What was set last. The session's own answer can have options that iOS added.
        private var applied: AVAudioSession.CategoryOptions?

        /// Setting the category sends route notifications, so only when something changes, or `always`.
        func apply(always: Bool = false) throws {
            let session = AVAudioSession.sharedInstance()
            let hasHandsFree = !PocketAudioSession.handsFreeInputs().isEmpty
            let options = PocketAudioSession.options(hasHandsFree: hasHandsFree, usesUpstreams: usesUpstreams)
            guard always || options != applied else { return }
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: options)
            applied = options
            let speaker = options.contains(.defaultToSpeaker) ? "on" : "off"
            let whose = usesUpstreams ? "upstream's" : "the fork's"
            OCLog.info(.audio, """
            Audio session: \(whose, privacy: .public) options, speaker option \(speaker, privacy: .public), \
            hands-free microphone offered \(hasHandsFree)
            """)
        }
    }

    private static func handsFreeInputs() -> [AVAudioSessionPortDescription] {
        (AVAudioSession.sharedInstance().availableInputs ?? []).filter { $0.portType == .bluetoothHFP }
    }

    /// A hands-free microphone with Meta's name first, else the first one.
    private static func preferGlassesInput() {
        let session = AVAudioSession.sharedInstance()
        let handsFree = handsFreeInputs()
        let glasses = handsFree.first { isGlasses($0.portName) }
        guard let input = glasses ?? handsFree.first else { return }
        guard session.currentRoute.inputs.first?.uid != input.uid else { return }
        try? session.setPreferredInput(input)
    }
}
