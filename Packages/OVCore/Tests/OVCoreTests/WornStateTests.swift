// OpenVision OC - WornStateTests.swift
// A "not worn" shorter than 2 s is ignored (docs/fork/DECISIONS.md 126).

import OVCore
import Testing

struct WornStateTests {
    @Test("Off for 2 s counts, and on again counts at once")
    func offAndOn() {
        var worn = WornState()
        #expect(worn.update(isWorn: true) == .none)
        #expect(worn.update(isWorn: false) == .wait)
        #expect(worn.update(isWorn: false) == .none, "one wait, not one for each reading")
        #expect(worn.settled() == true)
        #expect(worn.settled() == false)
        #expect(worn.update(isWorn: false) == .none)
        #expect(worn.update(isWorn: true) == .putOn)
    }

    @Test("Build 9.1, 13:27:27: \"not worn\" for 1.7 s is ignored, and the next one starts a new wait")
    func flicker() {
        var worn = WornState()
        _ = worn.update(isWorn: true)
        #expect(worn.update(isWorn: false) == .wait)
        #expect(worn.update(isWorn: true) == .ignored)
        #expect(worn.settled() == false, "a wait that ends late changes nothing")
        #expect(worn.update(isWorn: false) == .wait)
        #expect(worn.settled() == true)
    }

    @Test("Glasses that were off from the start didn't come off")
    func offFromTheStart() {
        var worn = WornState()
        #expect(worn.update(isWorn: false) == .none)
        #expect(worn.settled() == false)
        #expect(worn.update(isWorn: true) == .putOn)
    }
}
