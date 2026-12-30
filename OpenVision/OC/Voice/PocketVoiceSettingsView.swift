// OpenVision OC - PocketVoiceSettingsView.swift
// Settings > Voice Control: Pocket mode's wake phrase, recognizer, vocabulary, timing and voice, and
// upstream's meeting notes choices (docs/fork/PLAN.md section 7).

import AVFoundation
import OVCore
import SwiftUI

struct PocketVoiceSettingsView: View {
    @EnvironmentObject private var settingsManager: SettingsManager
    @State private var voiceName = ""
    @State private var photoProblem: String?

    private var voice: Binding<PocketVoiceSettings> { $settingsManager.settings.pocketVoice }

    var body: some View {
        Form {
            Section {
                TextField(PocketVoiceSettings.defaultWakePhrase, text: voice.wakePhrase)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("voice.wakePhrase")
            } header: {
                Text("Wake phrase")
            } footer: {
                Text("Two words with clear consonants work best. Changes on this screen apply the next time you "
                     + "start Pocket mode.")
            }

            Section {
                Toggle("Start listening when the app opens", isOn: voice.startsWhenOpened)
                    .accessibilityIdentifier("voice.startsWhenOpened")
            } header: {
                Text("Starting")
            } footer: {
                Text("Opening the app from closed starts Pocket mode, however you open it: a tap on its icon does "
                     + "too. Turn it on if Siri's \"start OpenVision\" opens the app but nothing listens.")
            }

            Section {
                Picker("Recognizer", selection: voice.recognizer) {
                    Text("Automatic").tag(RecognizerPlan.Preference.automatic)
                    Text("Dictation").tag(RecognizerPlan.Preference.dictation)
                    Text("Older recognizer").tag(RecognizerPlan.Preference.older)
                }
                .accessibilityIdentifier("voice.recognizer")
                TextField("Words to listen for", text: voice.vocabulary, axis: .vertical)
                    .autocorrectionDisabled()
            } header: {
                Text("Speech recognition")
            } footer: {
                Text("A change applies the next time you start Pocket mode. "
                     + "Always on this phone. Automatic uses Apple's newest recognizer, which ignores the "
                     + "list of words. "
                     + "Dictation listens for them and for the wake phrase. Separate the words with commas. "
                     + "Older recognizer is only for testing the one that stands in when the newer ones don't start. "
                     + "Diagnostics shows which one ran and how fast it was.")
            }

            Section {
                TextField("More phrases", text: voice.photoPhrases, axis: .vertical)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("voice.photoPhrases")
                Toggle("Save photos", isOn: savesPhotos)
                    .accessibilityIdentifier("voice.savesPhotos")
                if let photoProblem {
                    Text(photoProblem).font(.footnote).foregroundStyle(.orange)
                }
            } header: {
                Text("Photos")
            } footer: {
                Text("\"Take a photo\", \"what am I looking at\" and \"look at this\" always take one. Add more, "
                     + "separated by commas. \"Read this\" counts only at the end of a request. Save photos adds each "
                     + "one to your photo library; without it they are only sent to your agent.")
            }

            Section {
                slider("Silence before sending", voice.gracePeriod, 0.4...2, step: 0.1)
                slider("Follow-up window", voice.followUpWindow, 3...15, step: 1)
                slider("\"Still working\" after", voice.stillWorkingAfter, 10...60, step: 5)
                slider("Stop waiting after", voice.giveUpAfter, 60...300, step: 30)
            } header: {
                Text("Timing")
            } footer: {
                Text("If requests are cut off while you think, wait longer before sending. When the app stops waiting, "
                     + "the reply still goes to History.")
            }

            Section {
                NavigationLink {
                    VoiceSelectionView()
                } label: {
                    LabeledContent("Voice", value: voiceName)
                }
            } header: {
                Text("Speaking")
            } footer: {
                Text("System Default picks the best Indian English voice on this phone. For a better one, download an "
                     + "Enhanced or Premium voice in iOS Settings, Accessibility, Read & Speak. "
                     + "Replies don't use Kokoro yet.")
            }

            Section {
                Toggle(Briefings.setting, isOn: voice.speaksBriefings)
                    .accessibilityIdentifier("voice.speaksBriefings")
            } footer: {
                Text("Such as a morning brief from your agent. Only through the glasses or another headset, and only "
                     + "while the glasses say that they're worn. A message waits up to 10 minutes for that; Chat and "
                     + "History have it either way. A change applies the next time Pocket mode starts.")
            }

            Section {
                Toggle("Upstream's audio options", isOn: voice.usesUpstreamAudioOptions)
                    .accessibilityIdentifier("voice.upstreamAudio")
            } header: {
                Text("Glasses audio")
            } footer: {
                Text("Only for testing: it prefers the phone's speaker even with the glasses connected, as OpenVision "
                     + "does. Leave it off unless a test asks for it. A change applies the next time you start Pocket "
                     + "mode.")
            }

            Section("Meeting notes") {
                Picker("Language", selection: $settingsManager.settings.meetingLanguage) {
                    ForEach(MeetingLanguage.options) { Text($0.name).tag($0.id) }
                }
                Picker("Microphone", selection: $settingsManager.settings.meetingMicSource) {
                    ForEach(MeetingMicSource.allCases) { Text($0.displayName).tag($0) }
                }
            }
        }
        .navigationTitle("Voice Control")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            let picked = settingsManager.settings.selectedVoiceIdentifier
            voiceName = AppleSpeechRenderer.bestVoice(picked: picked)?.name ?? "None"
        }
    }

    /// Asks for the library when it is turned on, not in the middle of a photo.
    private var savesPhotos: Binding<Bool> {
        Binding {
            settingsManager.settings.pocketVoice.savesPhotos
        } set: { isOn in
            settingsManager.settings.pocketVoice.savesPhotos = isOn
            photoProblem = nil
            guard isOn else { return }
            Task {
                guard await !PhotoLibrary.mayAdd() else { return }
                settingsManager.settings.pocketVoice.savesPhotos = false
                photoProblem = PhotoLibrary.NotAllowed().localizedDescription
            }
        }
    }

    private func slider(
        _ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, step: Double
    ) -> some View {
        VStack(alignment: .leading) {
            LabeledContent(title, value: step < 1 ? String(format: "%.1f s", value.wrappedValue)
                : "\(Int(value.wrappedValue)) s")
            Slider(value: value, in: range, step: step)
                .accessibilityLabel(title)
        }
    }
}
