// OpenVision OC - VoiceMeetingNotes.swift
// Keeps the Meetings tab's button working. Upstream's voice screen used to start and stop meeting
// notes for it, and Pocket mode's screen replaces that one. Notes and Pocket mode both need the
// microphone, so Pocket mode stops while notes run and starts again after. Meeting notes aren't part
// of v1 (docs/fork/PLAN.md section 1): there is no spoken command and nothing is read out.

import UIKit

@MainActor
final class VoiceMeetingNotes: ObservableObject {
    static let shared = VoiceMeetingNotes()

    @Published private(set) var problem: String?

    private let notes = MeetingNotesController.shared
    private var isBusy = false
    private var resumesPocketMode = false
    /// Pocket mode starts again once the summary is written.
    private(set) var isResuming = false

    /// Takes over the Meetings tab's requests.
    func install() {
        notes.onToggleRequested = { [weak self] in
            Task { await self?.toggle() }
        }
        notes.onPreparing = nil
        notes.onStopRequested = { [weak self] in
            Task { await self?.stop() }
        }
        notes.onFailure = { [weak self] _ in
            Task {
                self?.problem = "Meeting notes stopped. What was transcribed is saved."
                await self?.stop()
            }
        }
    }

    private func toggle() async {
        if notes.isActive {
            await stop()
        } else {
            await start()
        }
    }

    private func start() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        problem = nil
        let pocketMode = PocketModeController.shared
        resumesPocketMode = pocketMode.isRunning
        pocketMode.stop(.meetingNotes)
        await pocketMode.microphoneReleased()
        useMeetingMicrophone()
        do {
            try await notes.start()
        } catch MeetingNotesError.cancelled {
            // `stop` did the rest.
        } catch {
            OCLog.error(.voice, "Meeting notes didn't start: \(error: error)")
            problem = error.localizedDescription
            await resumePocketMode()
        }
    }

    private func stop() async {
        guard notes.isActive, !notes.isStopping else { return }
        let outcome = await notes.stop()
        switch outcome {
        case .alreadyStopping:
            return
        case .savedInMemoryOnly:
            problem = "The meeting couldn't be saved to the phone. "
                + "Share it from the Meetings tab before you close the app."
        case .saved, .nothingTranscribed, .cancelledDuringSetup:
            break
        }
        // The summary first: it can't be written while Pocket mode runs.
        isResuming = resumesPocketMode
        switch outcome {
        case .saved(let meeting), .savedInMemoryOnly(let meeting):
            await notes.summarize(id: meeting.id)
        case .alreadyStopping, .nothingTranscribed, .cancelledDuringSetup:
            break
        }
        await resumePocketMode()
    }

    private func resumePocketMode() async {
        defer { isResuming = false }
        guard resumesPocketMode else { return }
        resumesPocketMode = false
        isResuming = true
        if UIApplication.shared.applicationState != .active {
            // iOS opens the microphone, and runs on-device models, only on screen.
            ResumeNotification.post()
            for await _ in NotificationCenter.default.notifications(named: UIApplication.didBecomeActiveNotification) {
                break
            }
        }
        await writeWaitingSummaries()
        guard !notes.isActive else { return }
        PocketModeController.shared.start()
    }

    private func writeWaitingSummaries() async {
        await notes.summarizeWaitingMeetings()
        // The app coming on screen may have begun one already.
        while notes.summarizingID != nil {
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    /// The same choice as upstream's voice screen makes.
    private func useMeetingMicrophone() {
        let glasses = GlassesManager.shared
        if SettingsManager.shared.settings.meetingMicSource == .glasses, glasses.isRegistered, !glasses.isStreaming,
           (try? AudioSessionManager.shared.configureForGlasses()) == true {
            return
        }
        try? AudioSessionManager.shared.configureForPhone()
    }
}
