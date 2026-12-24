// OpenVision OC - AudioNotifications.swift
// The one way to observe audio notifications, and the one queue that audio engines are stopped and
// released on (docs/fork/DECISIONS.md 106). Build 6.4 deadlocked: an engine posts
// AVAudioEngineConfigurationChange from its own queue and waits for every observer, its dealloc waits
// for that queue, and an observer on queue .main waits for the main thread, which was in the dealloc.
// So observers here run at once on the posting thread (queue nil) and must pass the news on without
// waiting. SwiftLint (.swiftlint-audio.yml) fails an observer on queue .main.

import AVFoundation
import Foundation

enum AudioNotifications {
    /// `handler` runs on whatever thread posts, possibly the engine's own: it must not wait, and must
    /// not touch or keep the engine. The token goes to `NotificationCenter.default.removeObserver`.
    static func observe(
        _ name: Notification.Name, object: Any? = nil, handler: @escaping @Sendable (Notification) -> Void
    ) -> any NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: name, object: object, queue: nil, using: handler)
    }

    /// The same, on the main actor a moment later, in order. The poster doesn't wait.
    static func observeOnMain(
        _ name: Notification.Name, object: Any? = nil, handler: @escaping @MainActor () -> Void
    ) -> any NSObjectProtocol {
        observe(name, object: object) { _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { handler() }
            }
        }
    }
}

enum AudioEngineQueue {
    /// Pocket mode's engine work, and every engine's end.
    static let shared = DispatchQueue(label: "openvision.audio-engine", qos: .userInitiated)
    /// An engine's queue may still hold it for a moment: if it let go last, it would wait for itself.
    static let graceBeforeRelease = 2.0

    /// Stops `engine` and lets go of it later, off the main thread. The caller drops its own reference.
    static func retire(_ engine: AVAudioEngine) {
        let engine = Unchecked(engine)
        shared.async {
            _ = OVCatchException {
                engine.value.inputNode.removeTap(onBus: 0)
                engine.value.stop()
            }
            release(engine.value)
        }
    }

    /// Keeps `object` a little longer, then releases it on this queue.
    static func release(
        _ object: AnyObject, on queue: DispatchQueue = shared, after seconds: Double = graceBeforeRelease
    ) {
        let object = Unchecked(object)
        queue.asyncAfter(deadline: .now() + seconds) {
            withExtendedLifetime(object) {}
        }
    }
}

/// Carries a value the caller hands over to another queue and no longer uses.
struct Unchecked<Value>: @unchecked Sendable {
    let value: Value

    init(_ value: Value) {
        self.value = value
    }
}
