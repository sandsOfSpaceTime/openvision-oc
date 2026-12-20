// OpenVision OC - GatewayClientTypes.swift
// GatewayClient's public types and request errors, and what it keeps per socket
// (docs/fork/PLAN.md sections 6 and 11).

import Foundation

extension GatewayClient {
    public struct Configuration: Sendable {
        /// The gateway's WebSocket URL. Don't log it.
        public var url: URL
        public var sessionKey: String
        /// `client.version` in `connect`.
        public var appVersion: String
        /// An IANA zone such as `Asia/Kolkata`.
        public var timeZone: String?
        /// How many messages `chat.history` asks for after each connect.
        public var historyLimit: Int

        public init(
            url: URL,
            sessionKey: String = GatewayClient.defaultSessionKey,
            appVersion: String,
            timeZone: String? = TimeZone.current.identifier,
            historyLimit: Int = 50
        ) {
            self.url = url
            self.sessionKey = sessionKey
            self.appVersion = appVersion
            self.timeZone = timeZone
            self.historyLimit = historyLimit
        }
    }

    /// What hello-ok granted.
    public struct Connection: Sendable, Equatable {
        public let serverVersion: String
        /// `token` after pairing with the shared token, `device-token` after that.
        public let authMethod: String?
        public let role: String
        public let scopes: [String]
        public let policy: HelloOk.Policy
    }

    public enum State: Sendable, Equatable {
        /// Not started, or stopped with `stop()`.
        case idle
        case connecting
        case connected(Connection)
        /// The socket closed or a connect failed; the next attempt is in `delayMs`.
        case reconnecting(delayMs: Int)
        /// The gateway holds a pairing request for approval. With approval polling on, the client
        /// connects every 3 s. `replaced` means the request id changed: the earlier request
        /// expired or was rejected, polling has stopped, and a new request is waiting.
        case waitingForApproval(requestId: String?, replaced: Bool)
        /// The gateway refused the device token, which is deleted: pair again with the shared
        /// token. The device key is kept.
        case pairAgain
        /// The gateway refused for a reason only you can fix. Nothing reconnects by itself.
        case stopped(ConnectStopReason)
    }

    /// A reply, as `ChatStreamReducer` reports it, and the session's own messages.
    public enum Reply: Sendable, Equatable {
        /// The run's whole text so far.
        case text(runId: String, fullText: String)
        /// The run ended, with its whole text, and how that text was found, for the log. A final
        /// with no text keeps the text that streamed (docs/fork/DECISIONS.md 93).
        case ended(runId: String, outcome: ChatStreamReducer.Outcome, text: String, shape: ChatReplyShape? = nil)
        /// An assistant message of the session that the live stream may not have shown, such as a
        /// reply sent with the message tool. Each once, by message id (docs/fork/DECISIONS.md 92).
        case sessionMessage(ChatSessionMessage)
        /// The run ended with no text and left no message: nothing more will come.
        case unanswered(runId: String)
    }

    public enum Event: Sendable, Equatable {
        case state(State)
        case reply(Reply)
        /// A socket closed: by the gateway, by the network (1006), or by this client.
        case closed(code: Int, reason: String)
        /// `sessions.messages.subscribe` failed on this socket, with the gateway's error code or
        /// `timeout`: session messages then come only from `chat.history` after a reconnect.
        case subscriptionFailed(code: String)
    }
}

/// Why a request failed.
public enum GatewayClientError: Error, Sendable, Equatable {
    /// No hello-ok yet, or the client is stopped.
    case notConnected
    /// The socket closed before the reply came. Requests are never replayed: retry them.
    case connectionLost
    /// No reply in 30 s.
    case timedOut
    /// The frame is bigger than the gateway's `maxPayload`.
    case payloadTooLarge(bytes: Int, limit: Int)
    /// The gateway answered with an error.
    case requestFailed(code: String, message: String)
    /// The reply couldn't be read.
    case invalidResponse
    /// The request couldn't be encoded.
    case encodingFailed

    /// A short sentence to speak.
    public var spokenMessage: String {
        switch self {
        case .notConnected:
            "I'm not connected to your agent."
        case .connectionLost:
            "The connection dropped before your agent answered."
        case .timedOut:
            "Your agent didn't answer in time."
        case .payloadTooLarge:
            "That's too big to send."
        case .requestFailed:
            "Your agent refused that request."
        case .invalidResponse:
            "Your agent's answer couldn't be read."
        case .encodingFailed:
            "That request couldn't be sent."
        }
    }
}

/// One socket and everything tied to it. Lives only on the client's actor.
final class GatewayLink {
    enum Phase {
        case awaitingChallenge
        case awaitingHello(requestId: String)
        case open(HelloOk)
    }

    let id: Int
    let socket: any GatewaySocket
    let outbox: AsyncStream<String>.Continuation
    var phase = Phase.awaitingChallenge
    /// The last frame `seq` seen.
    var lastSeq: Int?
    /// When the last frame arrived, on the client's clock.
    var lastActivity: Duration
    var reader: Task<Void, Never>?
    var writer: Task<Void, Never>?
    /// The challenge or hello-ok deadline.
    var deadline: Task<Void, Never>?
    var watchdog: Task<Void, Never>?
    /// Rechecks, reply recoveries, look-ups and whole-message fetches: they end with the socket.
    var tasks: [Task<Void, Never>] = []

    var isOpen: Bool {
        if case .open = phase {
            return true
        }
        return false
    }

    init(id: Int, socket: any GatewaySocket, outbox: AsyncStream<String>.Continuation, openedAt: Duration) {
        self.id = id
        self.socket = socket
        self.outbox = outbox
        lastActivity = openedAt
    }
}

/// A request waiting for its reply.
struct GatewayPendingRequest {
    enum Waiter {
        /// A caller of `send`, `abort` or `history`.
        case caller(CheckedContinuation<Data, any Error>)
        /// The client's own `chat.history`.
        case history(GatewayHistoryPurpose)
        /// The client's own `sessions.messages.subscribe`.
        case subscription
    }

    let linkId: Int
    let waiter: Waiter
    let timeout: Task<Void, Never>
}

/// Why the client asked for `chat.history` itself.
enum GatewayHistoryPurpose {
    /// After hello-ok: adopt the run in flight, and find the replies of runs that ended unseen.
    case connected
    /// The reducer needs the run's text so far.
    case baseline(runId: String)
    /// The run may have ended unseen: find its reply, and look once more unless `lastTry`.
    case recover(runId: String, lastTry: Bool)
    /// `sessions.changed` reset the session's history: report the messages it now has that
    /// haven't been seen.
    case reconcile
    /// The run ended with no text: report its messages, or that it left none.
    case unanswered(runId: String)
}

/// An event's name and frame `seq`.
struct GatewayEventEnvelope: Decodable {
    let event: String
    let seq: Int?
}

/// The reconnect jitter's random numbers, in a concrete type that `Backoff` can take `inout`.
struct JitterSource: RandomNumberGenerator, Sendable {
    var base: any RandomNumberGenerator & Sendable

    mutating func next() -> UInt64 {
        base.next()
    }
}

/// The client's clock, behind closures so the actor needn't be generic over it.
struct GatewayClock: Sendable {
    let sleep: @Sendable (Duration) async throws -> Void
    /// Time since the clock was wrapped.
    let elapsed: @Sendable () -> Duration

    init<C: Clock>(_ clock: C) where C.Duration == Duration {
        let start = clock.now
        sleep = { duration in
            try await clock.sleep(for: duration)
        }
        elapsed = {
            start.duration(to: clock.now)
        }
    }
}

extension ChatEvent.Kind {
    /// True for `final`, `aborted` and `error`.
    var endsRun: Bool {
        switch self {
        case .final, .aborted, .error:
            true
        case .status, .delta, .unknown:
            false
        }
    }

    /// The message a `final` or `aborted` event carries, if any.
    var endMessage: ChatMessage? {
        switch self {
        case let .final(message), let .aborted(message):
            message
        case .status, .delta, .error, .unknown:
            nil
        }
    }
}

/// The newest transcript seq the client has seen in this launch, and its session id: a reconcile
/// reports the assistant messages after it (docs/fork/DECISIONS.md 92). Seq numbers are never
/// compared across sessions.
struct GatewayReconcileMark: Equatable {
    var sessionId: String?
    var seq: Int
}

/// What a look through `chat.history` found of one run's reply (run-recovery-text.ts).
enum GatewayRecoveryOutcome: Equatable {
    /// The reply, its messages' shapes, and how many were fetched whole.
    case reply(String, shapes: [ChatMessageShape], fetchedWhole: Int)
    /// No reply, but the run's own turn is there: the run ended without one.
    case noReply
    /// Neither the reply nor the run's turn.
    case notFound
    /// The reply can't be had; the reason is one of run-recovery-text.ts's.
    case unavailable(String)
    /// The socket went, or the live stream took the run over: nothing to do.
    case cancelled
}
