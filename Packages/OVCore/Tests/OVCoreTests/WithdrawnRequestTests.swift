// OpenVision OC - WithdrawnRequestTests.swift
// Words the recognizer took back are sent only when there were enough of them, and never when they were
// the reply's own (docs/fork/DECISIONS.md 125).

@testable import OVCore
import Testing

struct WithdrawnRequestTests {
    @Test("Three words that were taken back are kept; two aren't")
    func minimum() {
        for (words, expected) in [("what time is it", "what time is it"), ("Turn it off.", "Turn it off."),
                                  ("yeah", nil), ("oh yeah", nil), ("", nil)] {
            var withdrawn = WithdrawnRequest()
            withdrawn.update(words, heard: words)
            withdrawn.update("", heard: "")
            #expect(withdrawn.request { _, _ in false } == expected, "\(words)")
        }
    }

    @Test("Words the echo check left out are never kept")
    func echo() {
        var withdrawn = WithdrawnRequest()
        withdrawn.update("the sea was calm", heard: "the sea was calm")
        withdrawn.update("", heard: "the sea was calm")
        #expect(withdrawn.request { _, _ in false } == nil)
    }

    @Test("Words that turn out to be the reply's own when they are about to be sent aren't")
    func lateEcho() {
        var echo = EchoGuard(phrase: "hey jarvis")
        echo.started("The sea was calm that night.", at: .zero)
        echo.ended(at: .seconds(3))
        var withdrawn = WithdrawnRequest()
        withdrawn.update("the sea was calm", heard: "the sea was calm", heardAt: Array(repeating: .seconds(1), count: 4))
        withdrawn.update("", heard: "")
        #expect(withdrawn.request { echo.isEcho($0, heardAt: $1) } == nil)
    }

    @Test("The newest words count")
    func newest() {
        var withdrawn = WithdrawnRequest()
        withdrawn.update("what time is", heard: "what time is")
        withdrawn.update("what time is it in Pune", heard: "what time is it in Pune")
        withdrawn.update("", heard: ".")
        #expect(withdrawn.request { _, _ in false } == "what time is it in Pune")
    }
}
