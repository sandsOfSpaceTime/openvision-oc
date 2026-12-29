// OpenVision OC - PhotoLimits.swift
// How big a photo may be when it is sent (docs/fork/PLAN.md section 6).

/// The gateway's limits for a photo.
public struct PhotoLimits: Sendable, Equatable {
    /// The long edge, in pixels.
    public static let longEdge = 1_600
    /// Without a connection to ask.
    public static let unknown = PhotoLimits(maxBytes: 4_000_000)

    /// The JPEG's own size, before base64.
    public let maxBytes: Int

    init(maxBytes: Int) {
        self.maxBytes = maxBytes
    }

    public init(_ policy: HelloOk.Policy) {
        // Base64 makes three bytes four, JSON may put a backslash before each slash, and the frame holds
        // your words as well.
        let room = max(0, policy.maxPayload - 32_768) / 100 * 72
        maxBytes = min(policy.attachments?.maxImageBytes ?? room, room)
    }
}
