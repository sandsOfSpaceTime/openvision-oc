// OpenVision OC - GlassesBatteryWarningTests.swift
// One warning below 15%, and another only after a charge.

import OVCore
import Testing

struct GlassesBatteryWarningTests {
    @Test("Below 15% it warns once, and again only after a charge")
    func warnsOnce() {
        var warning = GlassesBatteryWarning()
        #expect(warning.due == nil)
        warning.update(15)
        #expect(warning.due == nil)
        warning.update(14)
        #expect(warning.due == 14)
        warning.update(13)
        #expect(warning.due == 13, "until it was said, with the latest level")
        warning.said()
        for level in [12, 15, 14, 20, 3] {
            warning.update(level)
            #expect(warning.due == nil, "\(level)")
        }
        warning.update(60)
        warning.update(nil)
        #expect(warning.due == nil)
        warning.update(14)
        #expect(warning.due == 14)
    }
}
