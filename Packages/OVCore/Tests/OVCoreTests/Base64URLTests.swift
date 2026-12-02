// OpenVision OC - Base64URLTests.swift
// Base64url without padding: the encoding trap from docs/fork/PLAN.md section 12.

import Foundation
import OVCore
import Testing

struct Base64URLTests {
    @Test("Encodes in the URL alphabet, without padding")
    func encode() {
        // 0xFB 0xFF is "+/8=" in standard base64.
        #expect(Base64URL.encode(Data([0xFB, 0xFF])) == "-_8")
        #expect(Base64URL.encode(Data("f".utf8)) == "Zg")
        #expect(Base64URL.encode(Data("fo".utf8)) == "Zm8")
        #expect(Base64URL.encode(Data("foo".utf8)) == "Zm9v")
    }

    @Test("Decodes unpadded base64url, and refuses padding, the standard alphabet and bad lengths")
    func decode() {
        #expect(Base64URL.decode("-_8") == Data([0xFB, 0xFF]))
        #expect(Base64URL.decode("Zm9v") == Data("foo".utf8))
        #expect(Base64URL.decode("Zg") == Data("f".utf8))
        #expect(Base64URL.decode("Zg==") == nil)
        #expect(Base64URL.decode("+/8") == nil)
        #expect(Base64URL.decode("Zm9vY") == nil)
        #expect(Base64URL.decode("Zm9!") == nil)
    }

    @Test("Every length round-trips, with no '=', '+' or '/'", arguments: 0..<40)
    func roundTrip(length: Int) {
        let bytes = Data((0..<length).map { UInt8(truncatingIfNeeded: $0 &* 37 &+ 251) })
        let text = Base64URL.encode(bytes)
        #expect(!text.contains { "=+/".contains($0) })
        #expect(Base64URL.decode(text) == bytes)
    }
}
