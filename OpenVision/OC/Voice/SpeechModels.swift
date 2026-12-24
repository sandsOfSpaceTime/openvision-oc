// OpenVision OC - SpeechModels.swift
// The on-device speech models of SpeechTranscriber and DictationTranscriber (docs/fork/PLAN.md section
// 7; docs/fork/DECISIONS.md 113): whether iOS has them, downloading them, and the few languages iOS lets
// the app reserve, which Pocket mode shares with meeting notes. On build 7.3, after three hours in the
// background, iOS called every model missing until the app was started again, so "missing" isn't taken
// as final here, and everything iOS answers goes to the log.

import Foundation
import OVCore
import Speech

/// iOS's side of the models. The tests replace it.
@MainActor
protocol SpeechAssets {
    func status(of candidate: RecognizerPlan.Candidate) async -> AssetInventory.Status
    /// Nil when iOS says there is nothing to install.
    func installation(of candidate: RecognizerPlan.Candidate) async throws -> (any SpeechModelDownload)?
    var reserved: [String] { get async }
    var reservationLimit: Int { get }
    func reserve(_ locale: String) async throws
    func release(_ locale: String) async
}

protocol SpeechModelDownload: Sendable {
    var fraction: Double { get }
    func run() async throws
}

/// The speech model isn't there, or iOS says so.
struct SpeechModelMissing: LocalizedError {
    var errorDescription: String? { "The speech model isn't available." }
}

@MainActor
final class SpeechModels {
    static let shared = SpeechModels(assets: LiveSpeechAssets(), clock: ContinuousClock()) {
        guard MeetingNotesController.shared.isActive else { return nil }
        return MeetingLanguage.locale(for: SettingsManager.shared.settings.meetingLanguage).identifier
    }

    enum Readiness {
        case installed
        /// iOS says it's missing, but it may be wrong: starting it shows.
        case doubtful
    }

    enum User { case pocketMode, meetingNotes }

    static let secondTry = Duration.seconds(1)

    private let assets: any SpeechAssets
    private let clock: any Clock<Duration>
    /// The language Pocket mode last ran in.
    private var pocketModeLocale: String?
    /// The language meeting notes listen in, while they do.
    private let meetingLocale: @MainActor () -> String?

    init(
        assets: any SpeechAssets,
        clock: any Clock<Duration>,
        meetingLocale: @escaping @MainActor () -> String? = { nil }
    ) {
        self.assets = assets
        self.clock = clock
        self.meetingLocale = meetingLocale
    }

    // MARK: - Getting a model ready

    /// Sees to it that iOS has the model, and downloads it if it must. Throws only when iOS doesn't
    /// support it. Stopping returns at once: a download goes on by itself, for next time.
    func prepare(
        _ candidate: RecognizerPlan.Candidate, tries: Int, onStatus: @escaping @MainActor (String?) -> Void
    ) async throws -> Readiness {
        for number in 1...max(tries, 1) {
            let before = await assets.status(of: candidate)
            if before == .installed { return .installed }
            guard before != .unsupported else { throw SpeechModelMissing() }
            if number > 1 { try await clock.sleep(for: Self.secondTry) }
            let outcome = try await install(candidate, onStatus: onStatus)
            let after = await assets.status(of: candidate)
            let reserved = await assets.reserved
            OCLog.info(.voice, """
                \(candidate.name, privacy: .public): iOS said \(before.logName, privacy: .public), \
                then \(outcome, privacy: .public), then \(after.logName, privacy: .public); \
                \(reserved.count) of \(assets.reservationLimit) languages reserved
                """)
            if after == .installed { return .installed }
        }
        return .doubtful
    }

    /// Returns what happened, for the log.
    private func install(
        _ candidate: RecognizerPlan.Candidate, onStatus: @escaping @MainActor (String?) -> Void
    ) async throws -> String {
        let download: (any SpeechModelDownload)?
        do {
            // Asking reserves the language, so there has to be room.
            await makeRoom(for: candidate.locale, user: .pocketMode)
            download = try await assets.installation(of: candidate)
        } catch {
            OCLog.error(.voice, "Asking for the speech model failed: \(error: error)")
            return "no answer"
        }
        guard let download else { return "nothing to install" }
        OCLog.info(.voice, "Downloading the speech model")
        onStatus("Downloading the speech model (one time)…")
        defer { onStatus(nil) }
        let result = DownloadResult()
        Task.detached {
            do {
                try await download.run()
                result.end(nil)
            } catch {
                result.end(error)
            }
        }
        while !result.isDone {
            try await clock.sleep(for: .milliseconds(300))
            onStatus("Downloading the speech model (one time)… \(Int(download.fraction * 100))%")
        }
        if let error = result.error {
            OCLog.error(.voice, "Downloading the speech model failed: \(error: error)")
            return "a failed download"
        }
        return "a download"
    }

    // MARK: - Reservations

    /// Reserves the language that runs, so that iOS keeps its model. At iOS's limit another one goes,
    /// but never Pocket mode's for a meeting.
    func reserve(_ locale: String, for user: User) async {
        if user == .pocketMode { pocketModeLocale = locale }
        guard !SpeechReservations.contains(locale, in: await assets.reserved) else { return }
        do {
            try await assets.reserve(locale)
        } catch {
            OCLog.error(.voice, "Reserving a speech model failed: \(error: error)")
            guard await makeRoom(for: locale, user: user) else { return }
            do {
                try await assets.reserve(locale)
            } catch {
                OCLog.error(.voice, "Reserving a speech model failed again: \(error: error)")
            }
        }
    }

    /// Gives up reservations that trying engines left behind, for languages that then didn't run.
    func releaseLeftovers(notIn before: [String], running locale: String) async {
        let kept = before + [locale] + [meetingLocale()].compactMap { $0 }
        for left in await assets.reserved where !SpeechReservations.contains(left, in: kept) {
            OCLog.info(.voice, "Giving up a speech model reservation nothing uses")
            await assets.release(left)
        }
    }

    var reservedNow: [String] {
        get async { await assets.reserved }
    }

    /// At the limit, gives up a language nothing uses. Returns whether it did.
    @discardableResult
    private func makeRoom(for locale: String, user: User) async -> Bool {
        let reserved = await assets.reserved
        guard reserved.count >= assets.reservationLimit, !SpeechReservations.contains(locale, in: reserved) else {
            return false
        }
        let victim = SpeechReservations.victim(
            reserved: reserved,
            wanted: locale,
            pocketMode: user == .pocketMode ? locale : pocketModeLocale,
            inUse: [meetingLocale()].compactMap { $0 }
        )
        guard let victim else { return false }
        OCLog.info(.voice, "At iOS's limit of \(reserved.count) languages: giving up one nothing uses")
        await assets.release(victim)
        return true
    }
}

/// How a download ended, seen from another task.
private final class DownloadResult: @unchecked Sendable {
    private let lock = NSLock()
    private var hasEnded = false
    private var failure: (any Error)?

    var isDone: Bool { lock.withLock { hasEnded } }
    var error: (any Error)? { lock.withLock { failure } }

    func end(_ error: (any Error)?) {
        lock.withLock {
            failure = error
            hasEnded = true
        }
    }
}

extension AssetInventory.Status {
    var logName: String {
        switch self {
        case .unsupported: return "unsupported"
        case .supported: return "not installed"
        case .downloading: return "downloading"
        case .installed: return "installed"
        @unknown default: return "something new"
        }
    }
}

// MARK: - iOS

/// SpeechTranscriber or DictationTranscriber, set up for Pocket mode.
enum PocketTranscriber {
    case speech(SpeechTranscriber)
    case dictation(DictationTranscriber)

    var module: any SpeechModule {
        switch self {
        case .speech(let transcriber): return transcriber
        case .dictation(let transcriber): return transcriber
        }
    }

    static func make(for candidate: RecognizerPlan.Candidate) async throws -> PocketTranscriber {
        let wanted = Locale(identifier: candidate.locale)
        if candidate.engine == .speechTranscriber {
            guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) else {
                throw SpeechModelMissing()
            }
            return .speech(SpeechTranscriber(
                locale: locale,
                transcriptionOptions: [],
                reportingOptions: [.volatileResults, .fastResults],
                attributeOptions: []
            ))
        }
        guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: wanted) else {
            throw SpeechModelMissing()
        }
        return .dictation(DictationTranscriber(
            locale: locale,
            contentHints: [],
            transcriptionOptions: [.punctuation],
            reportingOptions: [.volatileResults],
            attributeOptions: []
        ))
    }
}

/// Every question goes to iOS with a new transcriber, so nothing an old one remembers can answer.
private struct LiveSpeechAssets: SpeechAssets {
    private struct Download: SpeechModelDownload, @unchecked Sendable {
        let request: AssetInstallationRequest
        var fraction: Double { request.progress.fractionCompleted }
        func run() async throws { try await request.downloadAndInstall() }
    }

    func status(of candidate: RecognizerPlan.Candidate) async -> AssetInventory.Status {
        guard let transcriber = try? await PocketTranscriber.make(for: candidate) else { return .unsupported }
        return await AssetInventory.status(forModules: [transcriber.module])
    }

    func installation(of candidate: RecognizerPlan.Candidate) async throws -> (any SpeechModelDownload)? {
        let module = try await PocketTranscriber.make(for: candidate).module
        return try await AssetInventory.assetInstallationRequest(supporting: [module]).map(Download.init)
    }

    var reserved: [String] {
        get async { await AssetInventory.reservedLocales.map(\.identifier) }
    }

    var reservationLimit: Int { AssetInventory.maximumReservedLocales }

    func reserve(_ locale: String) async throws {
        try await AssetInventory.reserve(locale: Locale(identifier: locale))
    }

    func release(_ locale: String) async {
        _ = await AssetInventory.release(reservedLocale: Locale(identifier: locale))
    }
}
