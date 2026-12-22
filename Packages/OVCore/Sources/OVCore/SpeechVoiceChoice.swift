// OpenVision OC - SpeechVoiceChoice.swift
// Which installed voice speaks (docs/fork/PLAN.md section 7): yours if you picked one that is still
// installed, else the best en-IN voice, else the best other English one. Picked from the installed
// voices, because on iOS 26 asking for a language can ignore the voice chosen in Settings.

public enum SpeechVoiceChoice {
    public struct Voice: Sendable, Equatable {
        public let id: String
        public let language: String
        /// Higher is better: 1 default, 2 enhanced, 3 premium.
        public let quality: Int
        /// A novelty or old synthetic voice, used only when you picked it.
        public let isNovelty: Bool

        public init(id: String, language: String, quality: Int, isNovelty: Bool = false) {
            self.id = id
            self.language = language
            self.quality = quality
            self.isNovelty = isNovelty
        }
    }

    /// The voice to speak with, or nil when no English voice is installed.
    public static func best(of voices: [Voice], picked: String?) -> Voice? {
        if let picked, let voice = voices.first(where: { $0.id == picked }) {
            return voice
        }
        let english = voices.filter { !$0.isNovelty && RecognizerPlan.normalized($0.language).hasPrefix("en-") }
        return english.min { (rank($0), $0.id) < (rank($1), $1.id) }
    }

    /// Lowest first: Indian English, then quality, then a fixed order.
    private static func rank(_ voice: Voice) -> Int {
        let language = RecognizerPlan.normalized(voice.language)
        let order = ["en-IN", "en-GB", "en-US"].firstIndex(of: language) ?? 3
        return (language == "en-IN" ? 0 : 1_000) - voice.quality * 10 + order
    }
}
