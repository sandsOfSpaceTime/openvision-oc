// OpenVision OC - PhotoRun.swift
// One photo, with a camera and a started session (docs/fork/DECISIONS.md 128): carries out PhotoAttempt's
// steps with the toolkit, and stops as soon as the glasses refuse.

import Foundation
import MWDATCamera
import MWDATCore
import OVCore
import UIKit

@MainActor
final class PhotoRun {
    private enum Signal: Sendable {
        case event(PhotoAttempt.Event)
        case photo(PhotoAttempt.Event, Data)
        /// No other way to take a photo would work either.
        case refused(GlassesProblem)
    }

    private let camera: Camera
    private let tokens = ListenerTokenBag()
    private let signals: AsyncStream<Signal>
    private let feed: AsyncStream<Signal>.Continuation
    private var attempt = PhotoAttempt()
    private var data: Data?
    private var liveFrame: UIImage?
    private var captureBegan = ContinuousClock.now

    init(camera: Camera, session: DeviceSession) {
        self.camera = camera
        (signals, feed) = AsyncStream<Signal>.makeStream()
        listenForPhotos(session)
        listenToStream()
    }

    /// The session failed or ended.
    func refuse(_ problem: GlassesProblem) {
        feed.yield(.refused(problem))
    }

    /// Lets the camera go before it returns. Throws a GlassesProblem, or CancellationError.
    func take(isNewSession: Bool) async throws -> GlassesPhoto {
        defer {
            tokens.clear()
            feed.finish()
            camera.stop()
        }
        if let path = try perform(attempt.start()) { return try photo(path, isNewSession) }
        for await signal in signals {
            let step = attempt.step
            let path = try perform(actions(for: signal))
            if attempt.step != step {
                let next = String(describing: attempt.step)
                OCLog.info(.glasses, "Photo: \(next, privacy: .public)")
            }
            if let path { return try photo(path, isNewSession) }
        }
        throw CancellationError()
    }

    private func photo(_ path: PhotoAttempt.Path, _ isNewSession: Bool) throws -> GlassesPhoto {
        let photo = path == .liveFrame ? liveFrame?.jpegData(compressionQuality: 0.9) : data
        guard let photo else { throw GlassesProblem.photoFailed }
        return GlassesPhoto(
            data: photo, path: path, isNewSession: isNewSession, captureToJPEG: captureBegan.duration(to: .now)
        )
    }

    private func actions(for signal: Signal) throws -> [PhotoAttempt.Action] {
        switch signal {
        case .refused(let problem):
            throw problem
        case .event(let event):
            return attempt.handle(event)
        case let .photo(event, photo):
            data = photo
            return attempt.handle(event)
        }
    }

    /// Returns how the photo was taken, once it is.
    private func perform(_ actions: [PhotoAttempt.Action]) throws -> PhotoAttempt.Path? {
        try Task.checkCancellation()
        for action in actions {
            switch action {
            case .startPhoto: camera.photo.start()
            case .takePhoto:
                captureBegan = .now
                camera.photo.capturePhoto(resolution: .medium, quality: .medium)
            case .stopPhoto: camera.photo.stop()
            case .startStream: camera.stream.start()
            case .stopStream: camera.stream.stop()
            case .takeFromStream:
                captureBegan = .now
                if !camera.stream.capturePhoto(format: .jpeg) { feed.yield(.event(.streamFailed)) }
            case let .startTimer(step, limit): startTimer(step, limit)
            case .finish(let path): return path
            case .useLiveFrame: return .liveFrame
            }
        }
        return nil
    }

    private func startTimer(_ step: PhotoAttempt.Step, _ limit: Duration) {
        let feed = feed
        Task {
            try? await Task.sleep(for: limit)
            feed.yield(.event(.timeout(step)))
        }
    }

    // MARK: - What the camera says

    private func listenForPhotos(_ session: DeviceSession) {
        let feed = feed
        camera.photo.statePublisher.listen { state in
            switch state {
            case .started: feed.yield(.event(.photoStarted))
            case .stopped: feed.yield(.event(.photoStopped))
            default: break
            }
        }.store(in: tokens)
        camera.photo.photoDataPublisher.listen { photo in
            feed.yield(.photo(.photoArrived, photo.imageData))
        }.store(in: tokens)
        camera.photo.errorPublisher.listen { error in
            let device = session.device
            let thermal = device?.thermalLevel, battery = device?.batteryLevel
            let readings = "heat \(thermal?.logName ?? "?"), battery \(battery.map { "\($0)%" } ?? "?")"
            OCLog.info(.glasses, "The glasses when the photo failed: \(readings, privacy: .public)")
            Self.failed(GlassesProblem(error, thermal: thermal, battery: battery), .photoFailed, feed)
        }.store(in: tokens)
    }

    private func listenToStream() {
        let feed = feed
        camera.stream.statePublisher.listen { state in
            switch state {
            case .streaming: feed.yield(.event(.streamStarted))
            case .stopped: feed.yield(.event(.streamStopped))
            default: break
            }
        }.store(in: tokens)
        camera.stream.photoDataPublisher.listen { photo in
            feed.yield(.photo(.streamPhotoArrived, photo.data))
        }.store(in: tokens)
        camera.stream.errorPublisher.listen { error in
            Self.failed(GlassesProblem(error), .streamFailed, feed)
        }.store(in: tokens)
        camera.stream.videoFramePublisher.listen { [weak self] frame in
            guard let image = frame.makeUIImage() else { return }
            Task { @MainActor in self?.liveFrame = image }
        }.store(in: tokens)
    }

    private nonisolated static func failed(
        _ problem: GlassesProblem, _ event: PhotoAttempt.Event, _ feed: AsyncStream<Signal>.Continuation
    ) {
        OCLog.error(.glasses, "Camera error: \(problem.kind, privacy: .public)")
        feed.yield(problem.refusesPhotos ? .refused(problem) : .event(event))
    }
}
