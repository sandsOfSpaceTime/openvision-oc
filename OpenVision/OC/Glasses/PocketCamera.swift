// OpenVision OC - PocketCamera.swift
// What Pocket mode needs from a camera (docs/fork/PLAN.md section 8): one photo when you ask, made small
// enough to send, and kept in memory unless you turn on saving. The tests replace the camera.

import Foundation
import ImageIO
import OVCore
import Photos
import UniformTypeIdentifiers

/// A photo as the glasses gave it.
struct GlassesPhoto: Sendable, Equatable {
    let data: Data
    let path: PhotoAttempt.Path
    let isNewSession: Bool
    let captureToJPEG: Duration
}

@MainActor
protocol PocketCamera: AnyObject {
    /// Throws a GlassesProblem when there is no photo, or CancellationError.
    func takePhoto() async throws -> GlassesPhoto
    /// Lets the glasses' camera session go.
    func release() async
    /// Adds a photo to the phone's library.
    func save(_ photo: Data) async throws
}

/// A photo ready to send.
struct FittedPhoto: Sendable, Equatable {
    let data: Data
    let width: Int
    let height: Int

    private static let qualities = [0.8, 0.6, 0.4, 0.25]

    /// At most `PhotoLimits.longEdge` pixels long, upright, and as a new JPEG without the original's
    /// metadata. Lowers the quality until it fits; throws a GlassesProblem when nothing does.
    nonisolated static func fit(_ original: Data, within limits: PhotoLimits) async throws -> FittedPhoto {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: PhotoLimits.longEdge
        ]
        guard let source = CGImageSourceCreateWithData(original as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw GlassesProblem.photoFailed
        }
        for quality in qualities {
            guard let jpeg = jpeg(image, quality: quality) else { throw GlassesProblem.photoFailed }
            if jpeg.count <= limits.maxBytes {
                return FittedPhoto(data: jpeg, width: image.width, height: image.height)
            }
        }
        throw GlassesProblem.photoTooBig
    }

    private nonisolated static func jpeg(_ image: CGImage, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data, UTType.jpeg.identifier as CFString, 1, nil
        ) else { return nil }
        let options = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}

/// The phone's photo library, to which the app may only add.
enum PhotoLibrary {
    struct NotAllowed: LocalizedError {
        var errorDescription: String? {
            "Photos aren't saved: allow OpenVision OC to add them in iOS Settings, Apps, OpenVision OC, Photos."
        }
    }

    /// Asks the first time.
    static func mayAdd() async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        return status == .authorized || status == .limited
    }

    static func add(_ photo: Data) async throws {
        guard await mayAdd() else { throw NotAllowed() }
        // Not on the main actor: Photos runs this on a queue of its own.
        let change: @Sendable () -> Void = {
            PHAssetCreationRequest.forAsset().addResource(with: .photo, data: photo, options: nil)
        }
        try await PHPhotoLibrary.shared().performChanges(change)
    }
}
