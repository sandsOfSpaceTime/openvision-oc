// OpenVision OC - Base64URL.swift
// Base64url without padding (RFC 4648 section 5): how the gateway carries device keys and
// signatures. Ported from OpenClawKit's DeviceIdentity.swift (OpenClaw 2026.11.3, MIT; see
// THIRD_PARTY_NOTICES.md).

import Foundation

/// Base64url without `=` padding, as the OpenClaw gateway expects for keys and signatures.
public enum Base64URL {
    /// `bytes` in the URL alphabet (`-` and `_` instead of `+` and `/`), without padding.
    public static func encode<Bytes: DataProtocol>(_ bytes: Bytes) -> String {
        Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// The bytes of unpadded base64url `text`, or nil when it isn't that.
    public static func decode(_ text: String) -> Data? {
        guard !text.contains(where: { "+/=".contains($0) }) else { return nil }
        var base64 = text
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        switch base64.count % 4 {
        case 1: return nil
        case 2: base64 += "=="
        case 3: base64 += "="
        default: break
        }
        return Data(base64Encoded: base64)
    }
}
