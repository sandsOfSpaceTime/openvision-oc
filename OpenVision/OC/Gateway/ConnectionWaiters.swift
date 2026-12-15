// OpenVision OC - ConnectionWaiters.swift
// Lets a turn wait for the gateway's next connection (GatewayService.send). Counts connections, so
// a turn that saw one drop waits for a later one, however late the news of the drop arrives.

import Foundation

@MainActor
final class ConnectionWaiters {
    private final class Waiter {
        let seen: Int
        let continuation: CheckedContinuation<Bool, Never>
        var timeout: Task<Void, Never>?

        init(seen: Int, continuation: CheckedContinuation<Bool, Never>) {
            self.seen = seen
            self.continuation = continuation
        }
    }

    /// How many connections there have been.
    private(set) var count = 0
    private var waiters: [Waiter] = []
    private let clock: any Clock<Duration>

    init(clock: any Clock<Duration>) {
        self.clock = clock
    }

    /// Waits until there have been more than `seen` connections. False when none came within
    /// `limit`, or after `failAll()`.
    func wait(after seen: Int, within limit: Duration) async -> Bool {
        if count > seen { return true }
        let clock = clock
        return await withCheckedContinuation { continuation in
            let waiter = Waiter(seen: seen, continuation: continuation)
            waiters.append(waiter)
            waiter.timeout = Task { [weak self] in
                try? await clock.sleep(for: limit)
                guard !Task.isCancelled else { return }
                self?.finish(waiter, false)
            }
        }
    }

    /// There is a new connection.
    func connected() {
        count += 1
        for waiter in waiters where count > waiter.seen {
            finish(waiter, true)
        }
    }

    /// No connection can come until you do something, such as pair again.
    func failAll() {
        for waiter in waiters {
            finish(waiter, false)
        }
    }

    private func finish(_ waiter: Waiter, _ isConnected: Bool) {
        guard let index = waiters.firstIndex(where: { $0 === waiter }) else { return }
        waiters.remove(at: index)
        waiter.timeout?.cancel()
        waiter.continuation.resume(returning: isConnected)
    }
}
