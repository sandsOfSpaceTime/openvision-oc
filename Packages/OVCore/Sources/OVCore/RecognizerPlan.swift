// OpenVision OC - RecognizerPlan.swift
// Which on-device recognizer to use, and in which language (docs/fork/PLAN.md section 7). Pure: the
// app asks iOS what this phone supports and tries the plan's entries in order. None means the phone
// can't recognise speech on the device, and then the app doesn't listen.

public enum RecognizerPlan {
    public enum Engine: String, Sendable, CaseIterable {
        case speechTranscriber = "SpeechTranscriber"
        case dictationTranscriber = "DictationTranscriber"
        /// SFSpeechRecognizer with `requiresOnDeviceRecognition`.
        case speechRecognizer = "SFSpeechRecognizer"
    }

    public enum Preference: String, Sendable, Codable, CaseIterable {
        /// SpeechTranscriber first.
        case automatic
        /// DictationTranscriber first: it takes the vocabulary list.
        case dictation
        /// SFSpeechRecognizer only: for testing it on a phone that has the newer ones.
        case older
    }

    public struct Candidate: Sendable, Equatable {
        public let engine: Engine
        /// The locale as the phone names it.
        public let locale: String

        public init(engine: Engine, locale: String) {
            self.engine = engine
            self.locale = locale
        }

        /// For Diagnostics, such as "SpeechTranscriber en-IN".
        public var name: String {
            "\(engine.rawValue) \(RecognizerPlan.normalized(locale))"
        }
    }

    /// The languages to try, best first.
    public static let locales = ["en-IN", "en-US"]

    /// - Parameter supported: each engine this phone has, with its on-device locales.
    public static func candidates(_ preference: Preference, supported: [Engine: [String]]) -> [Candidate] {
        let order: [Engine] = switch preference {
        case .automatic: [.speechTranscriber, .dictationTranscriber, .speechRecognizer]
        case .dictation: [.dictationTranscriber, .speechTranscriber, .speechRecognizer]
        case .older: [.speechRecognizer]
        }
        return order.flatMap { engine in
            locales.compactMap { wanted in
                supported[engine]?.first { normalized($0) == wanted }.map { Candidate(engine: engine, locale: $0) }
            }
        }
    }

    /// "en_IN" as "en-IN", without extensions such as "@rg=inzzzz".
    static func normalized(_ locale: String) -> String {
        String(locale.prefix { $0 != "@" }.map { $0 == "_" ? "-" : $0 })
    }
}

/// The words the recognizer is primed with.
public enum Vocabulary {
    /// AnalysisContext and SFSpeechRecognitionRequest take short lists.
    public static let limit = 100

    /// The wake phrase, then the list as typed: separated by commas or new lines, each once.
    public static func phrases(wakePhrase: String, list: String) -> [String] {
        var seen: Set<String> = []
        let typed = list.split { $0 == "," || $0.isNewline }.map { String($0).trimmingEdges() }
        let phrases = ([wakePhrase.trimmingEdges()] + typed).filter { phrase in
            !phrase.isEmpty && seen.insert(phrase.lowercased()).inserted
        }
        return Array(phrases.prefix(limit))
    }
}

/// Which speech model reservations to keep (docs/fork/DECISIONS.md 113). iOS lets an app reserve only a
/// few languages, Pocket mode and meeting notes share them, and iOS never drops one by itself.
public enum SpeechReservations {
    /// The reservation to give up so that `wanted` fits, or nil when every other one is needed.
    ///
    /// - Parameters:
    ///   - pocketMode: the language Pocket mode last ran in, which only Pocket mode's own may replace. Nil
    ///     when it hasn't run yet: then any language it might use is kept.
    ///   - inUse: languages something is listening in now.
    public static func victim(
        reserved: [String], wanted: String, pocketMode: String?, inUse: [String]
    ) -> String? {
        let kept = Set(([wanted] + inUse + (pocketMode.map { [$0] } ?? RecognizerPlan.locales)).map(RecognizerPlan.normalized))
        let free = reserved.filter { !kept.contains(RecognizerPlan.normalized($0)) }
        // One that Pocket mode could fall back to goes last.
        return free.first { !RecognizerPlan.locales.contains(RecognizerPlan.normalized($0)) } ?? free.first
    }

    public static func contains(_ locale: String, in reserved: [String]) -> Bool {
        reserved.contains { RecognizerPlan.normalized($0) == RecognizerPlan.normalized(locale) }
    }
}
