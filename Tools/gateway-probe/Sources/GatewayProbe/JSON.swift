// OpenVision OC - JSON.swift
// A parsed JSON value: enough to record frames with their secrets redacted and to check them.

import Foundation

enum JSON: Sendable, Equatable, Codable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSON])
    case object([String: JSON])

    /// Keys whose string values are always redacted, compared in lower case.
    private static let secretKeys: Set<String> = [
        "token", "devicetoken", "bootstraptoken", "password", "sharedtoken", "refreshtoken"
    ]
    static let redactedText = "<redacted>"

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSON].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSON].self))
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case let .bool(value):
            try container.encode(value)
        case let .number(value):
            if value == value.rounded(), abs(value) < 9_007_199_254_740_992 {
                try container.encode(Int64(value))
            } else {
                try container.encode(value)
            }
        case let .string(value):
            try container.encode(value)
        case let .array(value):
            try container.encode(value)
        case let .object(value):
            try container.encode(value)
        }
    }

    static func parse(_ text: String) -> JSON? {
        try? JSONDecoder().decode(JSON.self, from: Data(text.utf8))
    }

    /// Compact, with sorted keys.
    var text: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self) else { return "null" }
        return String(bytes: data, encoding: .utf8) ?? "null"
    }

    subscript(key: String) -> JSON? {
        if case let .object(object) = self {
            return object[key]
        }
        return nil
    }

    var string: String? {
        if case let .string(value) = self {
            return value
        }
        return nil
    }

    var number: Double? {
        if case let .number(value) = self {
            return value
        }
        return nil
    }

    var bool: Bool? {
        if case let .bool(value) = self {
            return value
        }
        return nil
    }

    var array: [JSON]? {
        if case let .array(value) = self {
            return value
        }
        return nil
    }

    var objectKeys: [String] {
        if case let .object(object) = self {
            return object.keys.sorted()
        }
        return []
    }

    /// This value with every secret replaced: the string values of secret keys, and any of
    /// `secrets` wherever it appears in a string.
    func redacted(secrets: [String]) -> JSON {
        switch self {
        case let .string(value):
            var scrubbed = value
            for secret in secrets where !secret.isEmpty {
                scrubbed = scrubbed.replacingOccurrences(of: secret, with: Self.redactedText)
            }
            return .string(scrubbed)
        case let .array(values):
            return .array(values.map { $0.redacted(secrets: secrets) })
        case let .object(object):
            var result: [String: JSON] = [:]
            for (key, value) in object {
                if Self.secretKeys.contains(key.lowercased()), case .string = value {
                    result[key] = .string(Self.redactedText)
                } else {
                    result[key] = value.redacted(secrets: secrets)
                }
            }
            return .object(result)
        case .null, .bool, .number:
            return self
        }
    }
}
