// OpenVision OC - PhotoCapture.swift
// Takes one photo with the glasses when you ask (docs/fork/PLAN.md section 8; docs/fork/DECISIONS.md 128).
// The device session is paused between photos and resumed for the next one, and ends with Pocket mode.
// Only one device session can exist, so GlassesManager's streaming and this take turns. PhotoRun takes the
// photo itself.

import Foundation
import MWDATCamera
import MWDATCore
import OVCore
import UIKit

@MainActor
final class PhotoCapture: PocketCamera {
    static let shared = PhotoCapture()

    /// A resumed session that hasn't started by then is replaced.
    private static let resumeLimit = Duration.seconds(5)
    private static let startLimit = Duration.seconds(15)
    private static let stopLimit = Duration.seconds(2)

    private var glasses: GlassesManager { .shared }
    private var wearables: any WearablesInterface { Wearables.shared }
    private var session: DeviceSession?
    /// Follows `session` until it has stopped.
    private var sessionWatch: Task<Void, Never>?
    private var sessionTokens = ListenerTokenBag()
    private var sessionProblem: GlassesProblem?
    /// `session` was asked to pause, and may not have yet.
    private var isPausing = false
    /// A photo is being taken, or the session is ending.
    private var isBusy = false
    private var run: PhotoRun?

    // MARK: - PocketCamera

    func takePhoto() async throws -> GlassesPhoto {
        try await waitForTurn()
        isBusy = true
        defer { isBusy = false }
        do {
            try await checkPermission()
            let photo = try await PhotoRetry.take { try await self.attempt() }
            OCLog.count(.photosCaptured)
            return photo
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            let problem = (error as? PhotoRefused)?.problem ?? GlassesProblem.from(error)
            glasses.report(problem, while: "taking a photo", show: false)
            throw problem
        }
    }

    /// One try. A session in which the glasses refuse ends, so the next try, or the next photo, gets a new
    /// one: on 30 December 2026 every refusal came in a resumed session (docs/fork/DECISIONS.md 133).
    private func attempt() async throws -> GlassesPhoto {
        let (session, isNew) = try await startedSession()
        do {
            let photo = try await capture(with: session, isNew: isNew)
            pause(session)
            return photo
        } catch let problem as GlassesProblem where problem.refusesPhotos {
            let which = isNew ? "a new" : "a resumed"
            OCLog.error(.glasses, """
            Photo refused in \(which, privacy: .public) session: \(problem.kind, privacy: .public)
            """)
            await endSession()
            throw PhotoRefused(problem: problem, wasResumed: !isNew)
        } catch {
            pause(session)
            throw error
        }
    }

    func release() async {
        while isBusy { try? await Task.sleep(for: .milliseconds(50)) }
        isBusy = true
        await endSession()
        isBusy = false
    }

    func save(_ photo: Data) async throws {
        try await PhotoLibrary.add(photo)
    }

    /// A photo that was cancelled may still be letting the camera go.
    private func waitForTurn() async throws {
        while isBusy { try await Task.sleep(for: .milliseconds(50)) }
        try Task.checkCancellation()
    }

    // MARK: - Permission

    /// Asking opens the Meta AI app, which iOS allows only from an app on screen.
    private func checkPermission() async throws {
        if let blocked = glasses.blockingProblem { throw blocked }
        guard glasses.isRegistered else { throw GlassesProblem.notRegistered }
        guard glasses.connectedDevice != nil else { throw GlassesProblem.notConnected }
        if try await wearables.checkPermissionStatus(.camera) == .granted { return }
        guard UIApplication.shared.applicationState == .active else {
            throw GlassesProblem.cameraPermissionNeedsPhone
        }
        OCLog.info(.glasses, "Asking for the glasses' camera")
        guard try await wearables.requestPermission(.camera) == .granted else {
            throw GlassesProblem.cameraPermissionDenied
        }
    }

    // MARK: - The device session

    private func startedSession() async throws -> (session: DeviceSession, isNew: Bool) {
        if let session {
            if sessionProblem?.refusesPhotos == true {
                // Only a new session says whether the glasses still refuse.
                OCLog.info(.glasses, "The glasses refused the last photo: a new session takes its place")
            } else {
                if await resume(session) { return (session, false) }
                try Task.checkCancellation()
                OCLog.info(.glasses, "The paused session didn't start again in time: a new one takes its place")
            }
            await endSession()
        }
        return (try await newSession(), true)
    }

    private func pause(_ session: DeviceSession) {
        guard self.session === session else { return }
        isPausing = true
        session.pause()
    }

    /// `resume` does nothing until the session has paused, so a photo right after another waits for that.
    private func resume(_ session: DeviceSession) async -> Bool {
        let states = session.stateStream()
        if session.state == .started, !isPausing { return true }
        let isStarted = await within(Self.resumeLimit) { () async -> Bool? in
            var isResumed = false
            if session.state == .paused {
                isResumed = true
                session.resume()
            }
            for await state in states {
                switch state {
                case .paused where !isResumed:
                    isResumed = true
                    session.resume()
                case .started where isResumed && session.state == .started:
                    return true
                case .stopping, .stopped:
                    return false
                default:
                    break
                }
            }
            return false
        }
        guard isStarted == true else { return false }
        isPausing = false
        return true
    }

    private func newSession() async throws -> DeviceSession {
        // Upstream's streaming holds a session of its own.
        await glasses.stopStreaming()
        guard let id = glasses.connectedDevice else { throw GlassesProblem.notConnected }
        if let device = wearables.deviceForIdentifier(id) {
            switch device.compatibility() {
            case .deviceUpdateRequired: throw GlassesProblem.firmwareUpdateRequired
            case .sdkUpdateRequired: throw GlassesProblem.sdkTooOld
            default: break
            }
        }
        let session = try wearables.createSession(deviceSelector: SpecificDeviceSelector(device: id))
        self.session = session
        isPausing = false
        sessionProblem = nil
        watch(session)
        let states = session.stateStream()
        do {
            try session.start()
            let isStarted = await within(Self.startLimit) { () async -> Bool? in
                for await state in states {
                    if state == .started { return true }
                    if state == .stopped { return false }
                }
                return false
            }
            try Task.checkCancellation()
            guard isStarted == true else {
                // The reason comes on its own, and can be a moment behind the state.
                try await Task.sleep(for: .milliseconds(200))
                throw sessionProblem ?? .sessionTimedOut
            }
        } catch {
            OCLog.count(.sessionsFailed)
            await endSession()
            throw error
        }
        OCLog.count(.sessionsStarted)
        return session
    }

    private func watch(_ session: DeviceSession) {
        let tokens = ListenerTokenBag()
        sessionTokens = tokens
        session.errorPublisher.listen { [weak self] error in
            Task { @MainActor in self?.sessionFailed(GlassesProblem(error), session) }
        }.store(in: tokens)
        let states = session.stateStream()
        sessionWatch = Task { [weak self] in
            for await state in states {
                self?.sessionChanged(to: state, session)
            }
        }
    }

    private func sessionFailed(_ problem: GlassesProblem, _ session: DeviceSession) {
        guard self.session === session else { return }
        OCLog.error(.glasses, "Photo session error: \(problem.kind, privacy: .public)")
        if sessionProblem == nil || !problem.isOther { sessionProblem = problem }
        if problem.refusesPhotos { run?.refuse(problem) }
    }

    private func sessionChanged(to state: DeviceSessionState, _ session: DeviceSession) {
        guard self.session === session else { return }
        OCLog.info(.glasses, "Photo session: \(state.description, privacy: .public)")
        glasses.sessionState = state
        guard state == .stopped else { return }
        run?.refuse(sessionProblem ?? .notConnected)
        // One that is still starting is let go by `newSession`, which has the reason.
        if !isBusy { forgetSession() }
    }

    private func endSession() async {
        guard let session else { return }
        let states = session.stateStream()
        session.stop()
        if session.state != .stopped {
            _ = await within(Self.stopLimit) { () async -> Bool? in
                for await state in states where state == .stopped { return true }
                return true
            }
        }
        forgetSession()
    }

    private func forgetSession() {
        sessionWatch?.cancel()
        sessionWatch = nil
        sessionTokens.clear()
        session = nil
        isPausing = false
        glasses.sessionState = nil
    }

    // MARK: - One photo

    private func capture(with session: DeviceSession, isNew: Bool) async throws -> GlassesPhoto {
        // A session can start although the glasses say that they're too hot, and says so before `run` listens.
        if let sessionProblem, sessionProblem.refusesPhotos { throw sessionProblem }
        // A raw stream stops while the phone is locked, but only a raw frame can be a photo by itself.
        let isOnScreen = UIApplication.shared.applicationState == .active
        let config = StreamConfiguration(
            videoCodec: isOnScreen ? .raw : .hvc1, resolution: .medium, frameRate: 15
        )
        guard let camera = try await attachCamera(to: session, config) else { throw GlassesProblem.photoFailed }
        let run = PhotoRun(camera: camera, session: session)
        self.run = run
        defer { self.run = nil }
        if session.state != .started || sessionProblem?.refusesPhotos == true {
            run.refuse(sessionProblem ?? .notConnected)
        }
        return try await run.take(isNewSession: isNew)
    }

    /// The last photo's camera can take a moment to let go.
    private func attachCamera(to session: DeviceSession, _ config: StreamConfiguration) async throws -> Camera? {
        for _ in 0..<10 {
            do {
                if let camera = try session.addCamera(config: config) { return camera }
            } catch DeviceSessionError.capabilityAlreadyActive {
                OCLog.info(.glasses, "The camera is still stopping")
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        return nil
    }

    // MARK: - Waiting

    /// What `work` returns, or nil after `limit` or when cancelled.
    private func within<Value: Sendable>(
        _ limit: Duration, _ work: @escaping @MainActor @Sendable () async -> Value?
    ) async -> Value? {
        await withTaskGroup(of: Value?.self) { group in
            group.addTask { await work() }
            group.addTask {
                try? await Task.sleep(for: limit)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}
