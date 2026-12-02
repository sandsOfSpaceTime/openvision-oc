// OpenVision OC - BackoffTests.swift
// Reconnect backoff (docs/fork/PLAN.md section 12): 1 s doubling to 30 s with jitter from a
// seeded generator, reset after a connection, and the server's retryAfterMs as a floor that
// beats the cap.

import OVCore
import Testing

struct BackoffTests {
    @Test("Each attempt's delay stays in [base, 1.2 × base], and at the cap in [25 s, 30 s]")
    func bounds() {
        var generator = SeededGenerator(seed: 2_026)
        var backoff = Backoff()
        for base in [1_000, 2_000, 4_000, 8_000, 16_000] {
            #expect(backoff.baseMs == base)
            let delay = backoff.nextDelayMs(using: &generator)
            #expect((base...base * 6 / 5).contains(delay), "base \(base) gave \(delay)")
        }
        for _ in 0..<20 {
            #expect(backoff.baseMs == 30_000)
            let delay = backoff.nextDelayMs(using: &generator)
            #expect((25_000...30_000).contains(delay), "the cap gave \(delay)")
        }
    }

    @Test("Without a server hint, no delay is ever above 30 s")
    func neverAboveCap() {
        for seed in UInt64(0)..<50 {
            var generator = SeededGenerator(seed: seed)
            var backoff = Backoff()
            for _ in 0..<12 {
                #expect(backoff.nextDelayMs(using: &generator) <= Backoff.maxMs)
            }
        }
    }

    @Test("A server retryAfterMs of 45 s beats the 30 s cap: [45 s, 54 s] at every attempt")
    func retryAfterBeatsCap() {
        var generator = SeededGenerator(seed: 45)
        var backoff = Backoff()
        for attempt in 1...12 {
            let delay = backoff.nextDelayMs(retryAfterMs: 45_000, using: &generator)
            #expect((45_000...54_000).contains(delay), "attempt \(attempt) gave \(delay)")
        }
    }

    @Test("A shorter retryAfterMs is still a floor, and a hint below the base changes nothing")
    func retryAfterIsAFloor() {
        var generator = SeededGenerator(seed: 5)
        var backoff = Backoff()
        let hinted = backoff.nextDelayMs(retryAfterMs: 5_000, using: &generator)
        #expect((5_000...6_000).contains(hinted))
        _ = backoff.nextDelayMs(using: &generator)
        _ = backoff.nextDelayMs(using: &generator)
        #expect(backoff.baseMs == 8_000)
        let belowBase = backoff.nextDelayMs(retryAfterMs: 500, using: &generator)
        #expect((8_000...9_600).contains(belowBase))
    }

    @Test("Server hints don't stop the doubling")
    func hintsStillAdvance() {
        var generator = SeededGenerator(seed: 6)
        var backoff = Backoff()
        for _ in 0..<4 {
            _ = backoff.nextDelayMs(retryAfterMs: 5_000, using: &generator)
        }
        let next = backoff.nextDelayMs(using: &generator)
        #expect((16_000...19_200).contains(next))
    }

    @Test("reset goes back to 1 s")
    func resetToOneSecond() {
        var generator = SeededGenerator(seed: 7)
        var backoff = Backoff()
        for _ in 0..<8 {
            _ = backoff.nextDelayMs(using: &generator)
        }
        backoff.reset()
        #expect(backoff.baseMs == Backoff.initialMs)
        #expect((1_000...1_200).contains(backoff.nextDelayMs(using: &generator)))
        #expect(backoff.baseMs == 2_000)
    }

    @Test("The same seed gives the same delays")
    func repeatable() {
        func delays(seed: UInt64) -> [Int] {
            var generator = SeededGenerator(seed: seed)
            var backoff = Backoff()
            return (0..<10).map { _ in backoff.nextDelayMs(using: &generator) }
        }
        #expect(delays(seed: 42) == delays(seed: 42))
        #expect(delays(seed: 42) != delays(seed: 43))
    }

    @Test("A negative hint is ignored, and an absurd one is held to what a timer can take")
    func extremeHints() {
        var generator = SeededGenerator(seed: 8)
        var backoff = Backoff()
        #expect((1_000...1_200).contains(backoff.nextDelayMs(retryAfterMs: -5, using: &generator)))
        #expect(backoff.nextDelayMs(retryAfterMs: Int.max, using: &generator) == Backoff.longestDelayMs)
    }
}
