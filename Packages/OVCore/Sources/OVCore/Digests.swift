// OpenVision OC - Digests.swift
// Hex digests over swift-crypto, so the same code runs on iOS and in the Linux tests.

import Crypto
import Foundation

/// Message digests for the fork's protocol code.
public enum Digests {
    private static let hexDigits = Array("0123456789abcdef")

    /// The SHA-256 of `bytes`, as 64 lowercase hex characters.
    public static func sha256Hex<Bytes: DataProtocol>(_ bytes: Bytes) -> String {
        var hex = ""
        hex.reserveCapacity(64)
        for byte in SHA256.hash(data: bytes) {
            hex.append(hexDigits[Int(byte >> 4)])
            hex.append(hexDigits[Int(byte & 0x0F)])
        }
        return hex
    }
}
