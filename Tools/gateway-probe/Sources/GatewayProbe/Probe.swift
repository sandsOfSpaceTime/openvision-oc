// OpenVision OC - Probe.swift
// The contract test's probe (docs/fork/PLAN.md section 12, layer 3). Each subcommand drives OVCore's
// GatewayClient through one step against a throwaway OpenClaw gateway and checks the outcome;
// contract/run.sh runs them in order and does the gateway's side (approve, revoke). Input comes
// only from the environment:
//   GATEWAY_PROBE_URL     the gateway's ws:// URL
//   GATEWAY_PROBE_TOKEN   the shared token, for wrong-token, pair and pair-remote
//   GATEWAY_PROBE_STATE   a directory for the device key and token, and the files run.sh reads
//   GATEWAY_PROBE_FRAMES  the JSONL file every frame is appended to, secrets redacted
//   GATEWAY_PROBE_ANSWER  the fake model's canned answer, for the chat steps
//   GATEWAY_PROBE_TEXTS   a JSON file of the fake model's scenario texts (fake-model.mjs --texts)
// Output is one line per milestone, with states, close codes, counts and text lengths only: never a
// token, a URL or an id. Exit 0 passes, 1 fails a check, 2 runs out of time, 64 is a usage error.

import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

struct ProbeFailure: Error {
    let message: String

    init(_ message: String) {
        self.message = message
    }
}

enum Output {
    static func line(_ text: String) {
        FileHandle.standardOutput.write(Data((text + "\n").utf8))
    }

    static func fail(_ text: String, exitCode: Int32) -> Never {
        FileHandle.standardError.write(Data((text + "\n").utf8))
        exit(exitCode)
    }
}

enum Step: String, CaseIterable, Sendable {
    case wrongToken = "wrong-token"
    case pair
    case pairRemote = "pair-remote"
    case chat
    case drop
    case finishedOffline = "finished-offline"
    case abort
    case stopWord = "stop-word"
    case typed
    case longOffline = "long-offline"
    case messageTool = "message-tool"
    case messageToolOffline = "message-tool-offline"
    case messageToolLong = "message-tool-long"
    case preamble
    case reset
    case brief
    case revoke

    /// The most a step may take before the probe gives up; run.sh's timeouts are a little longer.
    var deadline: Duration {
        switch self {
        case .wrongToken, .chat, .abort:
            .seconds(60)
        case .drop, .finishedOffline, .longOffline, .messageToolOffline, .messageToolLong, .preamble, .reset,
             .typed:
            .seconds(90)
        case .pair, .revoke, .stopWord, .messageTool, .brief:
            .seconds(120)
        case .pairRemote:
            .seconds(150)
        }
    }

    var needsToken: Bool {
        [.wrongToken, .pair, .pairRemote].contains(self)
    }

    var needsAnswer: Bool {
        [.chat, .drop, .finishedOffline, .abort, .stopWord, .typed].contains(self)
    }

    var needsTexts: Bool {
        [.longOffline, .messageTool, .messageToolOffline, .messageToolLong, .preamble, .reset, .brief].contains(self)
    }
}

@main
enum Probe {
    static func main() async {
        // Every file the probe makes is readable by its user only.
        umask(0o077)
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard arguments.count == 1, let step = Step(rawValue: arguments[0]) else {
            let steps = Step.allCases.map(\.rawValue).joined(separator: "|")
            Output.fail("usage: gateway-probe <\(steps)>", exitCode: 64)
        }
        let deadline = step.deadline
        let watchdog = Task.detached {
            try? await Task.sleep(for: deadline)
            guard !Task.isCancelled else { return }
            Output.fail("TIMEOUT \(step.rawValue): no result in \(Int(deadline / .seconds(1))) s", exitCode: 2)
        }
        do {
            let session = try ProbeSession(step: step)
            try await session.run()
            watchdog.cancel()
            Output.line("PASS \(step.rawValue)")
        } catch let failure as ProbeFailure {
            Output.fail("FAIL \(step.rawValue): \(failure.message)", exitCode: 1)
        } catch {
            Output.fail("FAIL \(step.rawValue): \(error.probeDescription)", exitCode: 1)
        }
    }
}
