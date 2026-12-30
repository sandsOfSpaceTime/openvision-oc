// OpenVision OC - OCLog.swift
// The fork's one logger (docs/fork/PLAN.md section 10). Each line goes to os.Logger, its redacted
// text as public and, when it has private parts, its full text as private; and to the redacted
// on-device log (DiagnosticsLog) that Diagnostics shows and exports. New code logs through this,
// never print; transcripts, URLs and ids go in with privacy: .private.

import Foundation
import os

enum OCLog {
    enum Category: String, CaseIterable {
        case app, glasses, voice, gateway, audio
        /// Upstream's print and NSLog calls (UpstreamLogShim.swift).
        case upstream
    }

    enum Level: String {
        case info = "I"
        case error = "E"

        var osLogType: OSLogType {
            switch self {
            case .info: return .default
            case .error: return .error
            }
        }
    }

    static let subsystem = Bundle.main.bundleIdentifier ?? "io.github.sandsofspacetime.openvision.oc"

    /// The redacted log on the device, in Application Support (not backed up).
    static let store = DiagnosticsLog(
        directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Diagnostics", isDirectory: true)
    )

    private static let loggers: [Category: Logger] = Dictionary(
        uniqueKeysWithValues: Category.allCases.map { ($0, Logger(subsystem: subsystem, category: $0.rawValue)) }
    )

    static func logger(_ category: Category) -> Logger {
        loggers[category] ?? Logger(subsystem: subsystem, category: category.rawValue)
    }

    static func info(_ category: Category, _ message: OCLogMessage) {
        log(.info, category, message)
    }

    static func error(_ category: Category, _ message: OCLogMessage) {
        log(.error, category, message)
    }

    /// os.Logger at debug level only, not the file: for bulky detail such as the toolkit's own log.
    static func debug(_ category: Category, _ message: OCLogMessage) {
        logger(category).debug("\(message.full, privacy: .private)")
    }

    static func log(
        _ level: Level, _ category: Category, _ message: OCLogMessage, to store: DiagnosticsLog = OCLog.store
    ) {
        let logger = logger(category)
        if message.hasPrivateParts {
            let redacted = message.redacted, full = message.full
            logger.log(level: level.osLogType, "\(redacted, privacy: .public) | \(full, privacy: .private)")
        } else {
            logger.log(level: level.osLogType, "\(message.redacted, privacy: .public)")
        }
        store.record(level: level.rawValue, category: category.rawValue, text: message.redacted)
    }

    static func count(_ counter: DiagnosticsCounter, by amount: Int = 1) {
        store.count(counter.rawValue, by: amount)
    }

    /// One counter per kind of glasses problem, such as "Glasses problem: tooHot".
    static func count(problem kind: String) {
        store.count("Glasses problem: \(kind)")
    }

    /// One counter per WebSocket close code, such as "OpenClaw closes with 1006".
    static func count(closeCode: Int) {
        store.count("OpenClaw closes with \(closeCode)")
    }
}

/// The counters Diagnostics shows, since launch.
enum DiagnosticsCounter: String {
    case registrationsStarted = "Registrations started here"
    case metaAIRequests = "Registration requests from Meta AI"
    case metaAICallbacks = "Meta AI callbacks"
    case sessionsStarted = "Glasses sessions started"
    case sessionsFailed = "Glasses sessions that didn't start"
    case photosCaptured = "Photos from the glasses"
    case streamErrors = "Stream errors"
    case audioRouteChanges = "Audio route changes"
    case audioRestarts = "Audio engine restarts"
    case gatewayConnects = "OpenClaw connections"
    /// Connections made after one was lost.
    case gatewayReconnects = "OpenClaw reconnections"
    case turnsResent = "OpenClaw turns sent again"
    case pairingStarted = "Pairing: started"
    case pairingWaiting = "Pairing: waited for approval"
    case pairingReplaced = "Pairing: request replaced"
    case pairingDone = "Pairing: paired"
    case pairingFailed = "Pairing: refused"
    case pocketModeStarts = "Pocket mode: started"
    case wakes = "Pocket mode: wake phrase heard"
    case bargeIns = "Pocket mode: replies interrupted"
    case listeningStops = "Pocket mode: listening stopped"
    case wrongWornStates = "Pocket mode: woken while the glasses said \"not worn\""
}
