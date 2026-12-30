// OpenVision OC - PhotoRecord.swift
// How one photo went, for Diagnostics (docs/fork/DECISIONS.md 72 and 128): numbers and names only.

public struct PhotoRecord: Sendable, Equatable {
    public var path: PhotoAttempt.Path
    /// False when the last photo's session was resumed.
    public var isNewSession: Bool
    /// From the request to the photo on the phone, "Taking a photo" included.
    public var requestToJPEG: Duration
    /// From the shutter to the photo on the phone.
    public var captureToJPEG: Duration
    public var receivedBytes: Int
    public var width: Int
    public var height: Int
    public var sentBytes: Int

    public init(
        path: PhotoAttempt.Path, isNewSession: Bool, requestToJPEG: Duration, captureToJPEG: Duration,
        receivedBytes: Int, width: Int, height: Int, sentBytes: Int
    ) {
        self.path = path
        self.isNewSession = isNewSession
        self.requestToJPEG = requestToJPEG
        self.captureToJPEG = captureToJPEG
        self.receivedBytes = receivedBytes
        self.width = width
        self.height = height
        self.sentBytes = sentBytes
    }

    public var summary: String {
        "\(path.rawValue), \(isNewSession ? "new" : "resumed") session, "
            + "request to JPEG \(Self.milliseconds(requestToJPEG)) ms, "
            + "capture to JPEG \(Self.milliseconds(captureToJPEG)) ms, "
            + "received \(receivedBytes) bytes, sent \(width) x \(height), \(sentBytes) bytes"
    }

    private static func milliseconds(_ duration: Duration) -> Int64 {
        duration.components.seconds * 1_000 + duration.components.attoseconds / 1_000_000_000_000_000
    }
}
