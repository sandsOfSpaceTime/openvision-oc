// OpenVision OC - DigestsTests.swift

import Foundation
import OVCore
import Testing

struct DigestsTests {
    /// The FIPS 180-2 known answers: proves swift-crypto builds and runs on every platform.
    @Test("SHA-256 matches the FIPS 180-2 vectors")
    func sha256KnownAnswers() {
        let empty = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        let abc = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        #expect(Digests.sha256Hex(Data()) == empty)
        #expect(Digests.sha256Hex(Data("abc".utf8)) == abc)
    }
}
