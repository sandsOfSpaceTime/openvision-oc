// OpenVision OC - ServeURL.swift
// The gateway's address as you type it in Settings > OpenClaw (docs/fork/PLAN.md sections 6 and
// 10): a wss:// URL and nothing else. It refuses plain ws:// and anything that could carry a secret
// in the address, such as upstream's ?token=. Printing one never shows the address.

import Foundation

/// Why a Serve URL was refused.
public enum ServeURLProblem: Error, Equatable, Sendable, CaseIterable {
    case empty
    /// `ws://` or `http://`: not encrypted.
    case notEncrypted
    /// Anything else that isn't `wss://`, `https://` and a bare host name included.
    case notWebSocket
    case noHost
    /// A user name or password before the host.
    case hasCredentials
    /// A `?query` or a `#fragment`.
    case hasQuery
    case unreadable

    /// A short sentence to show under the field.
    public var message: String {
        switch self {
        case .empty:
            "Enter your gateway's Serve URL."
        case .notEncrypted:
            "Use wss://. Plain ws:// and http:// aren't encrypted."
        case .notWebSocket:
            "Start the address with wss://."
        case .noHost:
            "The address has no host name."
        case .hasCredentials:
            "Remove the user name or password from the address."
        case .hasQuery:
            "Remove everything from the ? or # on. The token goes in its own field."
        case .unreadable:
            "That address can't be read."
        }
    }
}

/// A checked `wss://` address.
public struct ServeURL: Sendable, Equatable {
    public let url: URL

    /// The address in one spelling: lowercase scheme and host, without port 443 or a trailing
    /// slash. Two spellings of one gateway compare equal. Don't log it.
    public var canonical: String {
        url.absoluteString
    }

    public init(_ text: String) throws(ServeURLProblem) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw .empty }
        guard !trimmed.unicodeScalars.contains(where: CharacterSet.whitespacesAndNewlines.contains) else {
            throw .unreadable
        }
        let lowered = trimmed.lowercased()
        if lowered.hasPrefix("ws://") || lowered.hasPrefix("http://") {
            throw .notEncrypted
        }
        guard lowered.hasPrefix("wss://") else { throw .notWebSocket }
        guard var parts = URLComponents(string: trimmed, encodingInvalidCharacters: false) else {
            throw .unreadable
        }
        guard parts.user == nil, parts.password == nil else { throw .hasCredentials }
        guard parts.query == nil, parts.fragment == nil else { throw .hasQuery }
        guard let host = parts.host, !host.isEmpty else { throw .noHost }
        parts.scheme = "wss"
        parts.host = host.lowercased()
        if parts.port == 443 {
            parts.port = nil
        }
        while parts.path.hasSuffix("/") {
            parts.path.removeLast()
        }
        guard let url = parts.url else { throw .unreadable }
        self.url = url
    }
}

extension ServeURL: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        "ServeURL(<redacted>)"
    }

    public var debugDescription: String {
        description
    }

    public var customMirror: Mirror {
        Mirror(self, children: ["url": "<redacted>"], displayStyle: .struct)
    }
}
