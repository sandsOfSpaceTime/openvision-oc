// OpenVision OC - PocketVoiceSettings.swift
// Pocket mode's settings (docs/fork/PLAN.md section 7), saved inside AppSettings. Each field has its
// own default, so a file from an older build keeps what it has. Upstream's own voice settings,
// "Ok Vision" among them, stay as they are and aren't used.

import Foundation
import OVCore

struct PocketVoiceSettings: Codable, Equatable {
    static let defaultWakePhrase = "Hey Jarvis"
    static let defaultVocabulary = "MoonShot, LION, FRS5, OpenClaw"

    var wakePhrase = Self.defaultWakePhrase
    /// Words to listen for, separated by commas.
    var vocabulary = Self.defaultVocabulary
    var recognizer = RecognizerPlan.Preference.automatic
    /// Seconds of silence before a request is sent, all told.
    var gracePeriod = 0.7
    var followUpWindow = 6.0
    var stillWorkingAfter = 30.0
    var giveUpAfter = 120.0
    /// More phrases that take a photo, separated by commas.
    var photoPhrases = PhotoIntent.defaultList
    /// Adds each photo to the phone's library. Otherwise it is only in memory until it is sent.
    var savesPhotos = false
    /// Opening the app from closed starts Pocket mode (docs/fork/DECISIONS.md 135).
    var startsWhenOpened = false
    /// Speaks what your agent sends without being asked (docs/fork/DECISIONS.md 136).
    var speaksBriefings = true
    /// For testing: the audio session with upstream's options, the phone's speaker by default among them
    /// (docs/fork/DECISIONS.md 121).
    var usesUpstreamAudioOptions = false

    init() {}

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func read<Value: Decodable>(_ key: CodingKeys, _ fallback: Value) -> Value {
            ((try? container.decodeIfPresent(Value.self, forKey: key)) ?? nil) ?? fallback
        }
        wakePhrase = read(.wakePhrase, wakePhrase)
        vocabulary = read(.vocabulary, vocabulary)
        recognizer = read(.recognizer, recognizer)
        gracePeriod = read(.gracePeriod, gracePeriod)
        followUpWindow = read(.followUpWindow, followUpWindow)
        stillWorkingAfter = read(.stillWorkingAfter, stillWorkingAfter)
        giveUpAfter = read(.giveUpAfter, giveUpAfter)
        photoPhrases = read(.photoPhrases, photoPhrases)
        savesPhotos = read(.savesPhotos, savesPhotos)
        startsWhenOpened = read(.startsWhenOpened, startsWhenOpened)
        speaksBriefings = read(.speaksBriefings, speaksBriefings)
        usesUpstreamAudioOptions = read(.usesUpstreamAudioOptions, usesUpstreamAudioOptions)
    }

    /// The phrase in use: the default when the field is empty.
    var activeWakePhrase: String {
        wakePhrase.contains { $0.isLetter || $0.isNumber } ? wakePhrase : Self.defaultWakePhrase
    }

    var phrases: [String] {
        Vocabulary.phrases(wakePhrase: activeWakePhrase, list: vocabulary)
    }

    var timers: PocketMode.Settings {
        PocketMode.Settings(
            stillWorkingAfter: .seconds(stillWorkingAfter),
            giveUpAfter: .seconds(giveUpAfter),
            followUpWindow: .seconds(followUpWindow)
        )
    }
}
