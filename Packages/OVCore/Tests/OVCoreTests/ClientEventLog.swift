// OpenVision OC - ClientEventLog.swift
// More test doubles for GatewayClient (docs/fork/PLAN.md section 12): a device token store in
// memory, and a log of the client's events that tests wait on instead of sleeping.

@testable import OVCore
import Synchronization

/// A device token store in memory, recording what the client asked of it.
final class MemoryTokenStore: DeviceTokenStore, Sendable {
    enum Operation: Equatable {
        case load
        case save(DeviceToken)
        case delete
    }

    private struct State {
        var token: DeviceToken?
        var operations: [Operation] = []
    }

    private let state: Mutex<State>

    init(token: DeviceToken? = nil) {
        state = Mutex(State(token: token))
    }

    var token: DeviceToken? {
        state.withLock { $0.token }
    }

    var operations: [Operation] {
        state.withLock { $0.operations }
    }

    func loadDeviceToken() async throws -> DeviceToken? {
        state.withLock { state in
            state.operations.append(.load)
            return state.token
        }
    }

    func saveDeviceToken(_ token: DeviceToken) async throws {
        state.withLock { state in
            state.operations.append(.save(token))
            state.token = token
        }
    }

    func deleteDeviceToken() async throws {
        state.withLock { state in
            state.operations.append(.delete)
            state.token = nil
        }
    }
}

/// Everything the client reported, with waits for what a test expects next.
final class EventLog: Sendable {
    typealias Event = GatewayClient.Event

    private struct Waiter {
        let predicate: @Sendable (Event) -> Bool
        let continuation: CheckedContinuation<Event, Never>
    }

    private struct State {
        var events: [Event] = []
        /// `next` has matched or skipped every event before this index.
        var cursor = 0
        var waiter: Waiter?

        /// The first event from the cursor that matches, moving the cursor past it.
        mutating func take(_ predicate: (Event) -> Bool) -> Event? {
            while cursor < events.count {
                let event = events[cursor]
                cursor += 1
                if predicate(event) {
                    return event
                }
            }
            return nil
        }
    }

    private final class Storage: Sendable {
        let state = Mutex(State())

        func append(_ event: Event) {
            let matched = state.withLock { state -> (CheckedContinuation<Event, Never>, Event)? in
                state.events.append(event)
                guard let waiter = state.waiter, let match = state.take(waiter.predicate) else { return nil }
                state.waiter = nil
                return (waiter.continuation, match)
            }
            if let (continuation, match) = matched {
                continuation.resume(returning: match)
            }
        }
    }

    private let storage: Storage
    private let task: Task<Void, Never>

    init(_ events: AsyncStream<Event>) {
        let storage = Storage()
        self.storage = storage
        task = Task {
            for await event in events {
                storage.append(event)
            }
        }
    }

    deinit {
        task.cancel()
    }

    /// Every event so far.
    var all: [Event] {
        storage.state.withLock { $0.events }
    }

    var states: [GatewayClient.State] {
        all.compactMap { event in
            if case let .state(state) = event { state } else { nil }
        }
    }

    var replies: [GatewayClient.Reply] {
        all.compactMap { event in
            if case let .reply(reply) = event { reply } else { nil }
        }
    }

    /// The next event that matches, skipping the ones before it. One waiter at a time.
    func next(where predicate: @escaping @Sendable (Event) -> Bool) async -> Event {
        await withCheckedContinuation { (continuation: CheckedContinuation<Event, Never>) in
            let found = storage.state.withLock { state -> Event? in
                if let match = state.take(predicate) {
                    return match
                }
                state.waiter = Waiter(predicate: predicate, continuation: continuation)
                return nil
            }
            if let found {
                continuation.resume(returning: found)
            }
        }
    }

    /// Waits for the client to reach `expected`.
    func state(_ expected: GatewayClient.State) async {
        _ = await next { $0 == .state(expected) }
    }

    /// The next state the client reports.
    func nextState() async -> GatewayClient.State {
        let event = await next { event in
            if case .state = event { true } else { false }
        }
        guard case let .state(state) = event else { return .idle }
        return state
    }

    /// The next reply the client reports.
    func nextReply() async -> GatewayClient.Reply {
        let event = await next { event in
            if case .reply = event { true } else { false }
        }
        guard case let .reply(reply) = event else { return .text(runId: "", fullText: "") }
        return reply
    }

    /// The next socket close the client reports.
    func nextClose() async -> GatewaySocketClosed {
        let event = await next { event in
            if case .closed = event { true } else { false }
        }
        guard case let .closed(code, reason) = event else { return GatewaySocketClosed(code: 0, reason: "") }
        return GatewaySocketClosed(code: code, reason: reason)
    }

    /// The next `reconnecting` delay the client reports.
    func nextReconnectDelayMs() async -> Int {
        let event = await next { event in
            if case .state(.reconnecting) = event { true } else { false }
        }
        guard case let .state(.reconnecting(delayMs)) = event else { return -1 }
        return delayMs
    }
}

extension GatewayClient.Reply {
    /// The reply with an ending's shape left out, to compare with an expected reply; tests of the
    /// shape read it on its own.
    var withoutShape: Self {
        if case let .ended(runId, outcome, text, _) = self {
            return .ended(runId: runId, outcome: outcome, text: text)
        }
        return self
    }

    /// An ending's shape.
    var shape: ChatReplyShape? {
        if case let .ended(_, _, _, shape) = self {
            return shape
        }
        return nil
    }
}
