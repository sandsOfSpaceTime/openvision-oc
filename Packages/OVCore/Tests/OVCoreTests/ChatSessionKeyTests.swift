// OpenVision OC - ChatSessionKeyTests.swift
// Which session keys Settings > OpenClaw accepts (docs/fork/PLAN.md section 6).

import OVCore
import Testing

struct ChatSessionKeyTests {
    @Test("A key is trimmed and lowercased, and an empty one is the default", arguments: [
        ("agent:main:glasses", "agent:main:glasses"),
        (" Agent:Main:Glasses\n", "agent:main:glasses"),
        ("agent:main:glasses:test", "agent:main:glasses:test"),
        ("", "agent:main:glasses"),
        ("  ", "agent:main:glasses")
    ])
    func accepted(text: String, key: String) {
        #expect(ChatSessionKey.normalized(text) == key)
    }

    @Test("Any other form is refused", arguments: [
        "glasses", "agent:main", "agent::glasses", "agent:main:", "main:agent:glasses", "agent:main:my glasses"
    ])
    func refused(text: String) {
        #expect(ChatSessionKey.normalized(text) == nil)
    }
}
