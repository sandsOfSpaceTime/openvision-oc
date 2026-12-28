// OpenVision OC - OCLogMessage.swift
// A log line that knows which of its parts are private (docs/fork/PLAN.md section 10). Numbers,
// Bools and error codes go in plainly; text needs an explicit privacy level, so a transcript, URL or
// id can't reach a log by accident. OCLog sends `redacted` to the on-device file and to os.Logger as
// public, and `full` to os.Logger as private only. Foundation only.

import Foundation

enum OCLogPrivacy {
    /// Safe to keep in the exported log: states, kinds, counts, type names.
    case `public`
    /// Transcripts, URLs, ids, names, error text: kept out of the file, private in os.Logger.
    case `private`
}

struct OCLogMessage: ExpressibleByStringInterpolation {
    static let redactedMarker = "<private>"

    /// The line with every private value replaced by `<private>`.
    let redacted: String
    /// The line with every value.
    let full: String

    var hasPrivateParts: Bool { redacted != full }

    init(stringLiteral value: String) {
        redacted = value
        full = value
    }

    init(stringInterpolation: StringInterpolation) {
        redacted = stringInterpolation.redacted
        full = stringInterpolation.full
    }

    struct StringInterpolation: StringInterpolationProtocol {
        fileprivate var redacted = ""
        fileprivate var full = ""

        init(literalCapacity: Int, interpolationCount: Int) {
            redacted.reserveCapacity(literalCapacity)
            full.reserveCapacity(literalCapacity)
        }

        mutating func appendLiteral(_ literal: String) {
            redacted += literal
            full += literal
        }

        /// Any value, with the privacy level spelled out.
        mutating func appendInterpolation<T>(_ value: T, privacy: OCLogPrivacy) {
            let text = String(describing: value)
            full += text
            redacted += privacy == .public ? text : OCLogMessage.redactedMarker
        }

        mutating func appendInterpolation<T: BinaryInteger>(_ value: T) {
            appendPublic(String(value))
        }

        mutating func appendInterpolation(_ value: Double) {
            appendPublic(String(format: "%.2f", value))
        }

        mutating func appendInterpolation(_ value: Bool) {
            appendPublic(value ? "yes" : "no")
        }

        /// An error as its type (or domain) and code, which are public, then its text, which is private: an
        /// error's text can carry a URL, a device id or what the user said.
        mutating func appendInterpolation(error: any Error) {
            let nsError = error as NSError
            // An error straight from Objective-C has no type of its own, only a domain.
            let name = type(of: error) == NSError.self ? nsError.domain : "\(type(of: error))"
            appendPublic("\(name) \(nsError.code)")
            appendLiteral(" (")
            appendInterpolation(error.localizedDescription, privacy: .private)
            appendLiteral(")")
        }

        private mutating func appendPublic(_ text: String) {
            redacted += text
            full += text
        }
    }
}
