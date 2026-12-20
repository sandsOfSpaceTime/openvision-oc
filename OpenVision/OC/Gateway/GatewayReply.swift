// OpenVision OC - GatewayReply.swift
// The agent's replies as GatewayService passes them on, with who asked; and OVCore's outcomes,
// errors and states in the app's terms.

import Foundation
import OVCore

/// Who started a run, so each reply goes back to them.
enum TurnOrigin: Equatable {
    case chat
    case voice
}

/// A reply, and who asked. `origin` is nil for a run this launch didn't start, such as one still
/// going from before the app was closed, and for a session message that names no run.
struct GatewayReply: Equatable {
    let origin: TurnOrigin?
    let reply: GatewayClient.Reply

    var runId: String? { reply.runId }
}

/// Who started each recent run.
struct RunOrigins {
    private static let limit = 64
    /// Oldest first.
    private var runs: [(id: String, origin: TurnOrigin)] = []

    subscript(runId: String) -> TurnOrigin? {
        runs.last { $0.id == runId }?.origin
    }

    mutating func remember(_ runId: String, _ origin: TurnOrigin) {
        guard self[runId] == nil else { return }
        runs.append((runId, origin))
        if runs.count > Self.limit {
            runs.removeFirst(runs.count - Self.limit)
        }
    }
}

extension GatewayClient.Reply {
    /// The run it belongs to; a session message may name none.
    var runId: String? {
        switch self {
        case .text(let runId, _), .ended(let runId, _, _, _), .unanswered(let runId): return runId
        case .sessionMessage(let message): return message.runId
        }
    }
}

extension AIConnectionState {
    /// OVCore's state as upstream's.
    /// - Parameters:
    ///   - isPaused: the app is in the background without a voice session, or has no network.
    ///   - startProblem: why the client couldn't start.
    init(_ state: GatewayClient.State, isPaused: Bool, attempt: Int, startProblem: String?, isPaired: Bool) {
        switch state {
        case .pairAgain:
            self = .failed("Pair this phone again in Settings > OpenClaw.")
        case .stopped(let reason):
            self = .failed(reason.spokenMessage)
        case .waitingForApproval:
            self = .connecting
        case .idle:
            if let startProblem {
                self = .failed(startProblem)
            } else {
                self = isPaused && isPaired ? .suspended : .disconnected
            }
        case .connecting:
            self = isPaused ? .suspended : .connecting
        case .connected:
            self = isPaused ? .suspended : .connected
        case .reconnecting:
            self = isPaused ? .suspended : .reconnecting(attempt: max(attempt, 1))
        }
    }
}

extension ChatStreamReducer.Outcome {
    var logName: String {
        switch self {
        case .final: return "final"
        case .aborted: return "aborted"
        case .error: return "error"
        }
    }
}

extension GatewayClientError: @retroactive LocalizedError {
    public var errorDescription: String? { spokenMessage }

    /// The kind only: the gateway's own error text can quote the request.
    var logName: String {
        switch self {
        case .notConnected: return "not connected"
        case .connectionLost: return "connection lost"
        case .timedOut: return "timed out"
        case .payloadTooLarge: return "too large"
        case .requestFailed(let code, _): return "refused, \(code)"
        case .invalidResponse: return "unreadable answer"
        case .encodingFailed: return "not encodable"
        }
    }
}
