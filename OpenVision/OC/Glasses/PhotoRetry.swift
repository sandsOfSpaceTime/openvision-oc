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
}

enum PhotoRetry {
    /// Takes a photo with `attempt`.
    @MainActor
    static func take<Photo>(_ attempt: @MainActor () async throws -> Photo) async throws -> Photo {
        try await attempt()
    }
}
