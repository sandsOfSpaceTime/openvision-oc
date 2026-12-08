// OpenVision OC - StopCommandTests.swift
// Stop commands (docs/fork/PLAN.md sections 7 and 12; docs/fork/DECISIONS.md 51, 53 and 54): a
// request that is only one of OpenClaw's stop words, on either of the gateway's paths, is a stop
// command; anything more is a question. And the abort notice, byte for byte.

import Foundation
@testable import OVCore
import Testing

struct StopCommandTests {
    struct Row: Sendable, CustomTestStringConvertible {
        let request: String
        let isStop: Bool

        var testDescription: String {
            "\"\(request)\""
        }
    }

    static let rows: [Row] = [
        // Cased, punctuated and spaced as a recognizer writes them.
        Row(request: "stop", isStop: true),
        Row(request: "Stop.", isStop: true),
        Row(request: "STOP!", isStop: true),
        Row(request: "  please   STOP\u{2026} ", isStop: true),
        Row(request: "Stop, please.", isStop: false),
        Row(request: "stop please", isStop: true),
        Row(request: "Stop the agent!!", isStop: true),
        Row(request: "stop don\u{2019}t do anything", isStop: true),
        Row(request: "Stop don`t do anything.", isStop: true),
        Row(request: "Stop dont do anything", isStop: true),
        Row(request: "Do not do that.", isStop: true),
        Row(request: "Exit", isStop: true),
        Row(request: "halt", isStop: true),
        Row(request: "Abort?!", isStop: true),
        Row(request: "\"stop\"", isStop: false),
        Row(request: "(stop)", isStop: false),
        Row(request: "stop\u{3002}", isStop: true),
        Row(request: "Stop\u{00A0}run", isStop: true),
        Row(request: "Detén", isStop: true),
        Row(request: "Arrête !", isStop: true),
        Row(request: "Aufhören", isStop: true),
        Row(request: "\u{505C}\u{6B62}", isStop: true),
        Row(request: "\u{0421}\u{0442}\u{043E}\u{043F}", isStop: true),
        Row(request: "/stop", isStop: true),
        Row(request: "/STOP.", isStop: true),
        // Reply dispatch strips a sender prefix or an envelope first.
        Row(request: "Jarvis: stop", isStop: true),
        Row(request: "Contract test: stop.", isStop: true),
        Row(request: "[Mon 9:30] stop", isStop: true),
        Row(request: "[ctx] Jarvis: please stop", isStop: true),
        Row(request: "Note: stop the timer", isStop: false),
        // Questions and commands that only mention stopping.
        Row(request: "stop the timer", isStop: false),
        Row(request: "don't stop", isStop: false),
        Row(request: "stopwatch", isStop: false),
        Row(request: "Stop. What time is it?", isStop: false),
        Row(request: "Where is the bus stop?", isStop: false),
        Row(request: "Exit the app and stop", isStop: false),
        Row(request: "", isStop: false),
        Row(request: "   ", isStop: false),
        Row(request: "[Recent chat messages - for context] stop", isStop: false)
    ]

    @Test("A request that is only a stop word is a stop command", arguments: rows)
    func classify(row: Row) {
        #expect(StopCommand.isStopCommand(row.request) == row.isStop)
    }

    @Test("Every word in the list is a stop command as it stands, capitalised and with a full stop")
    func everyWord() {
        #expect(StopCommand.words.count == 43)
        for word in StopCommand.words {
            #expect(StopCommand.isStopCommand(word), "\(word)")
            #expect(StopCommand.isStopCommand(word.capitalized + "."), "\(word)")
        }
    }

    @Test("Normalisation: trimmed, lowercased, apostrophes straightened, spaces collapsed, trailing punctuation gone")
    func normalize() {
        #expect(StopCommand.normalize("  Stop   Don\u{2019}t  Do Anything!?\u{201D}  ") == "stop don't do anything")
        #expect(StopCommand.normalize("\u{FEFF}stop\u{3000}run\u{FF01}") == "stop run")
        #expect(StopCommand.normalize("stop ...") == "stop")
        #expect(StopCommand.normalize("(stop)") == "(stop")
        #expect(StopCommand.normalize("") == "")
    }

    @Test("Prefix stripping as reply dispatch does it: envelopes, then a sender prefix on each line")
    func structuralPrefixes() {
        #expect(StopCommand.stripStructuralPrefixes("Jarvis: stop") == "stop")
        #expect(StopCommand.stripStructuralPrefixes("[a] [b]  stop") == "stop")
        #expect(StopCommand.stripStructuralPrefixes("Ann: hi\nBob: stop") == "hi stop")
        #expect(StopCommand.stripStructuralPrefixes(#"Ann: stop\nnow"#) == "stop now")
        #expect(StopCommand.stripStructuralPrefixes("/stop: now") == "/stop: now")
        #expect(StopCommand.stripStructuralPrefixes("[x] /stop: now") == "now")
        #expect(StopCommand.stripStructuralPrefixes("no prefix") == "no prefix")
    }

    @Test("The abort notice, byte for byte: gear, variation selector, text")
    func notice() {
        #expect(Array(StopCommand.abortNotice.unicodeScalars.prefix(3)) == ["\u{2699}", "\u{FE0F}", " "])
        #expect(StopCommand.abortNotice.dropFirst(2) == "Agent was aborted.")
        #expect(StopCommand.isAbortNotice(StopCommand.abortNotice))
        #expect(StopCommand.isAbortNotice(" \u{2699}\u{FE0F} Agent was aborted. Stopped 2 sub-agents."))
        #expect(StopCommand.isAbortNotice(
            "\u{2699}\u{FE0F} Agent was aborted. Cancellation was incomplete for 1 sub-agent. Retry /stop."
        ))
        #expect(!StopCommand.isAbortNotice("Agent reply is already finalizing and can no longer be aborted."))
        #expect(!StopCommand.isAbortNotice("\u{2699}\u{FE0F} Agent was"))
    }
}
