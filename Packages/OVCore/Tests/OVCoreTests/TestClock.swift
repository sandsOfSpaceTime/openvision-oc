// OpenVision OC - TestClock.swift
// A clock that moves only when a test advances it, so no test sleeps (docs/fork/PLAN.md
// section 12). Tests wait until the client is asleep on it, then advance it.

import Synchronization

final class TestClock: Clock, Sendable {
    struct Instant: InstantProtocol {
        let offset: Duration

        func advanced(by duration: Duration) -> Instant {
            Instant(offset: offset + duration)
        }

        func duration(to other: Instant) -> Duration {
            other.offset - offset
        }

        static func < (lhs: Instant, rhs: Instant) -> Bool {
            lhs.offset < rhs.offset
        }
    }

    private struct Sleeper {
        let id: Int
        let deadline: Instant
        let continuation: CheckedContinuation<Void, any Error>
    }

    /// Waits until the pending sleeps' remaining times pass its check.
    private struct Waiter {
        let isReady: @Sendable ([Duration]) -> Bool
        let continuation: CheckedContinuation<Void, Never>
    }

    private struct State {
        var now = Instant(offset: .zero)
        var lastId = 0
        var sleepers: [Sleeper] = []
        var waiters: [Waiter] = []

        var remaining: [Duration] {
            sleepers.map { now.duration(to: $0.deadline) }
        }

        /// Takes the waiters whose check now passes.
        mutating func readyWaiters() -> [Waiter] {
            let remaining = remaining
            var ready: [Waiter] = []
            var waiting: [Waiter] = []
            for waiter in waiters {
                if waiter.isReady(remaining) {
                    ready.append(waiter)
                } else {
                    waiting.append(waiter)
                }
            }
            waiters = waiting
            return ready
        }
    }

    private let state = Mutex(State())

    var now: Instant {
        state.withLock { $0.now }
    }

    var minimumResolution: Duration {
        .zero
    }

    /// The pending sleeps' remaining times, shortest first.
    var pendingSleeps: [Duration] {
        state.withLock { $0.remaining.sorted() }
    }

    func sleep(until deadline: Instant, tolerance: Duration? = nil) async throws {
        let id = state.withLock { state in
            state.lastId += 1
            return state.lastId
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                enum Start { case cancelled, due, asleep([Waiter]) }
                let start = state.withLock { state -> Start in
                    if Task.isCancelled {
                        return .cancelled
                    }
                    if deadline <= state.now {
                        return .due
                    }
                    state.sleepers.append(Sleeper(id: id, deadline: deadline, continuation: continuation))
                    return .asleep(state.readyWaiters())
                }
                switch start {
                case .cancelled:
                    continuation.resume(throwing: CancellationError())
                case .due:
                    continuation.resume()
                case let .asleep(ready):
                    for waiter in ready {
                        waiter.continuation.resume()
                    }
                }
            }
        } onCancel: {
            let removed = state.withLock { state -> (Sleeper, [Waiter])? in
                guard let index = state.sleepers.firstIndex(where: { $0.id == id }) else { return nil }
                let sleeper = state.sleepers.remove(at: index)
                return (sleeper, state.readyWaiters())
            }
            if let (sleeper, ready) = removed {
                sleeper.continuation.resume(throwing: CancellationError())
                for waiter in ready {
                    waiter.continuation.resume()
                }
            }
        }
    }

    /// Waits until the pending sleeps' remaining times pass `isReady`.
    func waitUntil(_ isReady: @escaping @Sendable ([Duration]) -> Bool) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let ready = state.withLock { state -> Bool in
                if isReady(state.remaining) {
                    return true
                }
                state.waiters.append(Waiter(isReady: isReady, continuation: continuation))
                return false
            }
            if ready {
                continuation.resume()
            }
        }
    }

    /// Waits until at least `count` sleeps are pending.
    func sleepers(atLeast count: Int) async {
        await waitUntil { $0.count >= count }
    }

    /// Waits until a sleep with exactly `duration` left is pending.
    func sleeper(lasting duration: Duration) async {
        await waitUntil { $0.contains(duration) }
    }

    /// Moves the clock on and wakes every sleeper whose deadline has come, earliest first.
    func advance(by duration: Duration) {
        let (due, ready) = state.withLock { state -> ([Sleeper], [Waiter]) in
            state.now = state.now.advanced(by: duration)
            let now = state.now
            let due = state.sleepers.filter { $0.deadline <= now }.sorted { $0.deadline < $1.deadline }
            state.sleepers.removeAll { $0.deadline <= now }
            return (due, state.readyWaiters())
        }
        for sleeper in due {
            sleeper.continuation.resume()
        }
        for waiter in ready {
            waiter.continuation.resume()
        }
    }

    /// Waits for `sleepers` pending sleeps, then advances.
    func advance(by duration: Duration, afterSleepers sleepers: Int) async {
        await self.sleepers(atLeast: sleepers)
        advance(by: duration)
    }
}
