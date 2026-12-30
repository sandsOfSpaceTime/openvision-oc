// OpenVision OC - PhotoRetry.swift
// A photo that the glasses refuse is tried once more, in a new session (docs/fork/DECISIONS.md 133). On 30
// December 2026 all four refusals came in a resumed session, with cool glasses and a full battery, while
// every photo in a new session worked.

import OVCore

/// The glasses refused one try at a photo.
struct PhotoRefused: Error {
    let problem: GlassesProblem
    /// The session was the last photo's, resumed.
    let wasResumed: Bool

    /// Only when nothing explains it: heat and an empty battery are no better in a new session.
    var triesAgain: Bool {
        switch problem {
        case .healthCritical:
            return PhotoRefusal(isHot: nil, battery: nil, wasResumed: wasResumed).triesAgain
        case .photoRefused(let battery):
            return PhotoRefusal(isHot: false, battery: battery, wasResumed: wasResumed).triesAgain
        default:
            return false
        }
    }
}

enum PhotoRetry {
    /// Takes a photo with `attempt`, which ends its session when the glasses refuse, so that a second try
    /// gets a new one.
    @MainActor
    static func take<Photo>(_ attempt: @MainActor () async throws -> Photo) async throws -> Photo {
        do {
            return try await attempt()
        } catch let refused as PhotoRefused where refused.triesAgain {
            try Task.checkCancellation()
            OCLog.info(.glasses, "The photo is tried once more, in a new session")
            return try await attempt()
        }
    }
}
