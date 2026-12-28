// OpenVision OC - Diagnostics.swift
// Starts the diagnostics that run for the app's lifetime: a launch line naming the build, and audio
// route changes, logged as port types (BluetoothHFP, Speaker) with the port names private.
// GlassesManager.configure() calls start() from the app's init. It also moves Keychain items saved by
// an earlier build to this fork's protection class (SecretStore).

import AVFoundation
import Foundation

enum Diagnostics {
    private static let startOnce: Void = {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let iOS = "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
        OCLog.info(.app, "Launched \(BuildInfo.current, privacy: .public) on iOS \(iOS, privacy: .public)")
        SecretStore.tightenAll()
        _ = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: nil
        ) { note in
            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            let reason = raw.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            let route = AVAudioSession.sharedInstance().currentRoute
            let old = note.userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription
            let before = old.map(Diagnostics.routeSummary) ?? "unknown"
            let speaker = AVAudioSession.sharedInstance().categoryOptions.contains(.defaultToSpeaker) ? "on" : "off"
            OCLog.count(.audioRouteChanges)
            let summary = Diagnostics.routeSummary(route)
            let names = Diagnostics.portNames(route)
            let why = Diagnostics.reasonName(reason)
            OCLog.info(.audio, """
            Route changed (\(why, privacy: .public)): \(summary, privacy: .public) [\(names, privacy: .private)], \
            before: \(before, privacy: .public), speaker option \(speaker, privacy: .public)
            """)
        }
    }()

    static func start() {
        _ = startOnce
    }

    /// "in MicrophoneBuiltIn, out Speaker": port types only, which name no device.
    static func routeSummary(_ route: AVAudioSessionRouteDescription) -> String {
        let inputs = route.inputs.map(\.portType.rawValue).joined(separator: " + ")
        let outputs = route.outputs.map(\.portType.rawValue).joined(separator: " + ")
        return "in \(inputs.isEmpty ? "none" : inputs), out \(outputs.isEmpty ? "none" : outputs)"
    }

    /// The ports' names, such as the glasses' Bluetooth name: private.
    static func portNames(_ route: AVAudioSessionRouteDescription) -> String {
        (route.inputs + route.outputs).map(\.portName).joined(separator: ", ")
    }

    static func reasonName(_ reason: AVAudioSession.RouteChangeReason?) -> String {
        guard let reason else { return "unknown" }
        switch reason {
        case .newDeviceAvailable: return "new device"
        case .oldDeviceUnavailable: return "device gone"
        case .categoryChange: return "category change"
        case .override: return "override"
        case .wakeFromSleep: return "wake"
        case .noSuitableRouteForCategory: return "no suitable route"
        case .routeConfigurationChange: return "configuration change"
        case .unknown: return "unknown"
        @unknown default: return "other"
        }
    }
}
