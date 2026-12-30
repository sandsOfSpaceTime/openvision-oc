// OpenVision OC - PocketModeController+Glasses.swift
// What the glasses say about themselves, in Pocket mode: taking them off pauses it, putting them on goes on
// (docs/fork/DECISIONS.md 113 and 126), and a low battery is said once.

import Foundation
import OVCore

extension PocketModeController {
    /// Taking the glasses off pauses, if they are the microphone: on the phone's own it goes on.
    func glassesChanged(_ reading: GlassesReading) {
        batteryWarning.update(reading.battery)
        briefings.isWorn = reading.isWorn
        if reading.isWorn != true { hushBriefing("the glasses don't say that they're worn") }
        if let isWorn = reading.isWorn {
            switch worn.update(isWorn: isWorn) {
            case .none: break
            case .wait: startTimer(.comingOff, WornState.settle) { $0.glassesCameOff() }
            case .ignored:
                cancel(.comingOff)
                OCLog.info(.glasses, "A short \"not worn\" was ignored")
            case .putOn: handle(.glassesOn)
            }
        }
        if state == .armed { warnAboutBattery() }
    }

    private func glassesCameOff() {
        guard worn.settled(), environment.audio.usesGlasses else { return }
        handle(.glassesOff)
    }

    /// Once, and never into a reply.
    func warnAboutBattery() {
        guard let level = batteryWarning.due else { return }
        batteryWarning.said()
        OCLog.info(.glasses, "Said that the glasses' battery is low")
        environment.speaker.speak("Your glasses' battery is at \(level) percent.")
    }

    /// Whether anything reached the app while the glasses said "not worn" (docs/fork/DECISIONS.md 126).
    func noteWorn(from old: PocketMode.State, to new: PocketMode.State) {
        if !old.isWithoutGlasses, new.isWithoutGlasses {
            whileOff.begin(at: now)
        } else if old.isWithoutGlasses, !new.isWithoutGlasses {
            whileOff.end(at: now)
            if let summary = whileOff.summary(at: now) { OCLog.info(.glasses, "\(summary, privacy: .public)") }
        }
    }
}
