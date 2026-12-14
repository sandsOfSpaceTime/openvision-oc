// OpenVision OC - ServeURLTests.swift
// Which addresses Settings > OpenClaw accepts (docs/fork/PLAN.md sections 6 and 10).

import Foundation
import OVCore
import Testing

struct ServeURLTests {
    @Test("A wss:// address is accepted in one spelling", arguments: [
        ("wss://gateway.example", "wss://gateway.example"),
        ("  wss://gateway.example/\n", "wss://gateway.example"),
        ("WSS://Gateway.Example:443//", "wss://gateway.example"),
        ("wss://gateway.example:8443", "wss://gateway.example:8443"),
        ("wss://gateway.example/Claw/", "wss://gateway.example/Claw")
    ])
    func accepted(text: String, canonical: String) throws {
        let address = try ServeURL(text)
        #expect(address.canonical == canonical)
        #expect(address.url.scheme == "wss")
        #expect(try ServeURL(canonical) == address)
    }

    @Test("Anything else is refused with its reason", arguments: [
        ("", ServeURLProblem.empty),
        (" \n", .empty),
        ("ws://gateway.example", .notEncrypted),
        ("HTTP://gateway.example", .notEncrypted),
        ("https://gateway.example", .notWebSocket),
        ("gateway.example", .notWebSocket),
        ("wss:gateway.example", .notWebSocket),
        ("wss://", .noHost),
        ("wss:///path", .noHost),
        ("wss://me@gateway.example", .hasCredentials),
        ("wss://me:secret@gateway.example", .hasCredentials),
        ("wss://gateway.example?token=secret", .hasQuery),
        ("wss://gateway.example/#token=secret", .hasQuery),
        ("wss://gate way.example", .unreadable),
        ("wss://gateway.example/a<b", .unreadable)
    ])
    func refused(text: String, problem: ServeURLProblem) {
        #expect(throws: problem) { try ServeURL(text) }
    }

    @Test("Every problem has its own sentence")
    func messages() {
        let messages = ServeURLProblem.allCases.map(\.message)
        #expect(Set(messages).count == messages.count)
        #expect(messages.allSatisfy { $0.hasSuffix(".") })
    }

    @Test("Printing an address never shows it")
    func redacted() throws {
        let address = try ServeURL("wss://gateway.example/claw")
        var dumped = ""
        dump(address, to: &dumped)
        for text in ["\(address)", String(reflecting: address), dumped, "\([address])"] {
            #expect(!text.contains("example"))
            #expect(!text.contains("claw"))
        }
    }
}
