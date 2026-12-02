// OpenVision OC - Backoff.swift
// Reconnect delays (docs/fork/PLAN.md sections 6 and 12): 1 s doubling to 30 s, with jitter, and
// the server's retryAfterMs as a floor that also beats the 30 s cap. The doubling and the jitter
// window are the reference client's: OpenClaw 2026.11.3, packages/retry/src/index.ts and
// packages/gateway-client/src/protocol-client.ts (MIT; see THIRD_PARTY_NOTICES.md).

/// Delays between reconnect attempts. Call `reset()` after each hello-ok.
public struct Backoff: Sendable, Equatable {
    public static let initialMs = 1_000
    public static let maxMs = 30_000
    /// The longest delay ever returned: what a timer can hold (2^31 - 1 ms, about 24.8 days).
    public static let longestDelayMs = 2_147_483_647
    /// Delays spread up to 20 % above their base.
    static let spread = 1.2

    /// The next attempt's base delay, before jitter: 1 s, 2 s, 4 s and so on up to 30 s.
    public private(set) var baseMs = initialMs

    public init() {}

    /// The delay before the next attempt, in milliseconds; the base then doubles, up to 30 s.
    ///
    /// Without a server hint the delay falls in [base, 1.2 × base] and never above 30 s, so at the
    /// cap it falls in [25 s, 30 s]. A `retryAfterMs` above the base is a floor: the delay falls in
    /// [retryAfterMs, 1.2 × retryAfterMs], even above 30 s, because the cap limits only our own
    /// doubling and never shortens a wait the server asked for. The window shifts instead of
    /// clamping, so clients don't bunch up at the cap or at a shared server floor. A hint doesn't
    /// stop the doubling: the attempt after it starts from the next base.
    public mutating func nextDelayMs<Generator: RandomNumberGenerator>(
        retryAfterMs: Int? = nil,
        using generator: inout Generator
    ) -> Int {
        let serverFloor = Double(min(max(retryAfterMs ?? 0, 0), Self.longestDelayMs))
        let base = max(Double(baseMs), serverFloor)
        let ceiling = max(Double(Self.maxMs), serverFloor * Self.spread)
        let lower = max(serverFloor, min(base, ceiling / Self.spread))
        let upper = min(base * Self.spread, ceiling)
        let delay = lower + Double.random(in: 0..<1, using: &generator) * (upper - lower)
        baseMs = min(baseMs * 2, Self.maxMs)
        return Int(min(delay.rounded(.up), Double(Self.longestDelayMs)))
    }

    /// `nextDelayMs(retryAfterMs:using:)` with the system's random numbers.
    public mutating func nextDelayMs(retryAfterMs: Int? = nil) -> Int {
        var generator = SystemRandomNumberGenerator()
        return nextDelayMs(retryAfterMs: retryAfterMs, using: &generator)
    }

    /// Back to 1 s. Call it after each hello-ok, as the reference client does.
    public mutating func reset() {
        baseMs = Self.initialMs
    }
}
