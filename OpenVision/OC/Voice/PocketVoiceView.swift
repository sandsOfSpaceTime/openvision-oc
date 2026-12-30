// OpenVision OC - PocketVoiceView.swift
// The Voice tab: Pocket mode's state, microphone and words, and its Start and Stop. It replaces
// upstream's VoiceAgentView in builds that offer only OpenClaw (decision 101).

import OVCore
import SwiftUI

/// What MainTabView shows in the Voice tab.
struct PocketVoiceTab: View {
    var body: some View {
        if OCBuild.hidesBackends {
            PocketVoiceView()
        } else {
            VoiceAgentView()
        }
    }
}

struct PocketVoiceView: View {
    @EnvironmentObject private var settingsManager: SettingsManager
    @ObservedObject private var pocketMode = PocketModeController.shared
    @ObservedObject private var gateway = GatewayService.shared
    @ObservedObject private var notes = MeetingNotesController.shared
    @ObservedObject private var notesBridge = VoiceMeetingNotes.shared

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                ScrollView {
                    VStack(spacing: 20) {
                        stateHeader
                        if let problem = pocketMode.problem ?? notesBridge.problem {
                            Label(problem, systemImage: "exclamationmark.triangle.fill")
                                .font(.subheadline)
                                .foregroundStyle(.orange)
                                .accessibilityIdentifier("voice.problem")
                        }
                        if settingsManager.settings.showTranscripts {
                            words("You", pocketMode.heardText)
                            words("Your agent", pocketMode.replyText)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding()
                }
                #if DEBUG
                if MockPhotoButton.isShown { MockPhotoButton() }
                #endif
                button
            }
            .navigationTitle("Voice")
            .navigationBarTitleDisplayMode(.inline)
        }
        .onAppear {
            gateway.start()
            notesBridge.install()
            pocketMode.appOpened()
        }
    }

    private var stateHeader: some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 64))
                .foregroundStyle(pocketMode.isRunning ? Theme.accent : Color.secondary)
                .symbolEffect(.pulse, isActive: pocketMode.isRunning)
                .accessibilityHidden(true)
                .padding(.top, 24)
            Text(title)
                .font(.title2.bold())
                .accessibilityIdentifier("voice.state")
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if !pocketMode.inputName.isEmpty {
                Label(pocketMode.inputName, systemImage: "mic.fill")
                    .font(.footnote)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.quaternary, in: Capsule())
                    .accessibilityLabel("Microphone: \(pocketMode.inputName)")
                    .accessibilityIdentifier("voice.input")
            }
        }
    }

    @ViewBuilder
    private func words(_ who: String, _ text: String) -> some View {
        if !text.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(who)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                MarkdownText(text: text)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var button: some View {
        // What the button showed when it was tapped: a second tap on Start must not stop.
        let isRunning = pocketMode.isRunning
        return Button {
            if isRunning {
                pocketMode.stop(.button)
            } else {
                pocketMode.start()
            }
        } label: {
            Text(pocketMode.isRunning ? "Stop" : "Start Pocket mode")
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        }
        .buttonStyle(.borderedProminent)
        .tint(pocketMode.isRunning ? .red : Theme.accent)
        .disabled(notes.isActive)
        .padding()
        .accessibilityIdentifier("voice.start")
    }

    private var phrase: String { settingsManager.settings.pocketVoice.activeWakePhrase }

    private var icon: String {
        switch pocketMode.state {
        case .off, .paused: return "waveform.slash"
        case .armed: return "ear"
        case .capturing, .followUp: return "waveform"
        case .thinking: return "ellipsis.bubble"
        case .speaking: return "speaker.wave.2.fill"
        }
    }

    private var title: String {
        if notes.isActive { return "Meeting notes are running" }
        if pocketMode.isStarting { return "Starting" }
        switch pocketMode.state {
        case .off: return "Off"
        case .armed: return "Say \"\(phrase)\""
        case .capturing: return "Listening"
        case .thinking(let unsent): return unsent == nil ? "Thinking" : "Waiting for the connection"
        case .speaking: return "Speaking"
        case .followUp: return "Anything else?"
        case .paused: return "Paused"
        }
    }

    private var detail: String {
        if let status = pocketMode.status { return status }
        if notes.isActive { return "Stop them in the Meetings tab to use Pocket mode." }
        switch pocketMode.state {
        case .off: return "Nothing is listening. Speech is recognised on this phone, and only what you ask is sent."
        case .armed: return "Then ask your question."
        case .capturing: return "Stop talking to send it."
        case .thinking: return "Say \"stop\" to cancel."
        case .speaking: return "Talk over it to interrupt."
        case .followUp: return "You can ask again without \"\(phrase)\"."
        case .paused(let reasons):
            return reasons.contains(.glassesOff)
                ? "Put your glasses back on to go on. After 10 minutes it stops."
                : "Listening goes on when the interruption ends."
        }
    }
}
