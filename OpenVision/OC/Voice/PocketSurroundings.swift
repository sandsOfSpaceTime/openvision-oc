// OpenVision OC - PocketSurroundings.swift
// What Pocket mode learns from, and asks of, the phone around it (docs/fork/PLAN.md sections 7 and 8):
// whether the app is on screen, the glasses' worn state and battery, the "Tap to resume" notification,
// and time to finish in the background.

import Combine
import MWDATCore
import OVCore
import UIKit
import UserNotifications

struct GlassesReading: Equatable, Sendable {
    /// Nil when the glasses don't say.
    var isWorn: Bool?
    var battery: Int?
}

extension GlassesReading {
    init(_ state: DeviceState?) {
        switch state?.donState {
        case .donned: isWorn = true
        case .doffed: isWorn = false
        default: isWorn = nil
        }
        battery = state?.batteryLevel.map { Int($0) }
    }
}

/// Everything here does nothing by default, for tests that don't need it.
@MainActor
struct PocketSurroundings {
    var glasses: AnyPublisher<GlassesReading, Never> = Empty().eraseToAnyPublisher()
    var isOnScreen: () -> Bool = { true }
    /// The app came on screen.
    var cameOnScreen: AnyPublisher<Void, Never> = Empty().eraseToAnyPublisher()
    var askToNotify: () -> Void = {}
    var postResumeNotification: () -> Void = {}
    var clearResumeNotification: () -> Void = {}
    /// Asks iOS for time while no microphone keeps the app running, or gives it back.
    var needsTime: (Bool) -> Void = { _ in }
    /// Pocket mode stopped: work that waited for it may run.
    var didStop: () -> Void = {}

    static func live() -> PocketSurroundings {
        let time = BackgroundTime()
        return PocketSurroundings(
            glasses: GlassesManager.shared.stateMonitor.$state
                .map { GlassesReading($0) }
                .removeDuplicates()
                .eraseToAnyPublisher(),
            isOnScreen: { UIApplication.shared.applicationState == .active },
            cameOnScreen: NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
                .map { _ in }
                .eraseToAnyPublisher(),
            askToNotify: { ResumeNotification.askPermission() },
            postResumeNotification: { ResumeNotification.post() },
            clearResumeNotification: { ResumeNotification.clear() },
            needsTime: { $0 ? time.begin() : time.endSoon() },
            didStop: {
                Task { await MeetingNotesController.shared.summarizeWaitingMeetings() }
            }
        )
    }
}

/// iOS gives an app without sound about 30 s in the background.
@MainActor
private final class BackgroundTime {
    private var task = UIBackgroundTaskIdentifier.invalid

    func begin() {
        let old = task
        task = UIApplication.shared.beginBackgroundTask(withName: "Pocket mode") { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
        end(old)
    }

    /// The stopped cue and the notification still need a moment.
    func endSoon() {
        let old = task
        task = .invalid
        guard old != .invalid else { return }
        Task {
            try? await Task.sleep(for: .seconds(2))
            end(old)
        }
    }

    private func end() {
        let old = task
        task = .invalid
        end(old)
    }

    private func end(_ old: UIBackgroundTaskIdentifier) {
        guard old != .invalid else { return }
        UIApplication.shared.endBackgroundTask(old)
    }
}

/// "Listening stopped. Tap to resume."
enum ResumeNotification {
    static let identifier = "pocket-mode-resume"

    /// The first time Pocket mode starts; iOS asks only once.
    static func askPermission() {
        Task {
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        }
    }

    static func post() {
        let content = UNMutableNotificationContent()
        content.title = "Listening stopped"
        content.body = "Tap to resume."
        // Heard even when iOS refuses the stopped cue.
        content.sound = .default
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error { OCLog.error(.voice, "The Tap to resume notification wasn't posted: \(error: error)") }
        }
    }

    static func clear() {
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
    }
}

/// Upstream's notification delegate shows notifications and has no use for taps; this adds the one
/// Pocket mode needs.
extension NotificationForegroundPresenter {
    @objc(userNotificationCenter:didReceiveNotificationResponse:withCompletionHandler:)
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let isTap = response.actionIdentifier == UNNotificationDefaultActionIdentifier
        if isTap, response.notification.request.identifier == ResumeNotification.identifier {
            Task { @MainActor in
                // After meeting notes, their summary comes first and then Pocket mode.
                guard !VoiceMeetingNotes.shared.isResuming else { return }
                PocketModeController.shared.startOnScreen()
            }
        }
        completionHandler()
    }
}
