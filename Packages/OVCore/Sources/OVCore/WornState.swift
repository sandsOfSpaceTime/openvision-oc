// OpenVision OC - WornState.swift
// The glasses' worn state without its short mistakes (docs/fork/DECISIONS.md 126): on 29 December 2026
// it said "not worn" for 1.7 s while they were worn. Pure: the app runs the clock.

/// Whether the glasses are worn: "not worn" counts only once it has lasted.
public struct WornState: Sendable, Equatable {
    /// A "not worn" shorter than this is ignored.
    public static let settle = Duration.seconds(2)

    public enum Step: Sendable, Equatable {
        case none
        /// The glasses say they came off: call `settled` after `settle`, unless `ignored` comes first.
        case wait
        /// They said "worn" again in time.
        case ignored
        case putOn
    }

    private enum State: Sendable, Equatable {
        case unknown, worn, comingOff, off
    }

    private var state = State.unknown

    public init() {}

    /// What the glasses say now. Leave readings out in which they don't say.
    public mutating func update(isWorn: Bool) -> Step {
        switch (state, isWorn) {
        case (.worn, false):
            state = .comingOff
            return .wait
        case (.comingOff, true):
            state = .worn
            return .ignored
        case (.off, true):
            state = .worn
            return .putOn
        case (.unknown, _):
            state = isWorn ? .worn : .off
            return .none
        case (.worn, true), (.comingOff, false), (.off, false):
            return .none
        }
    }

    /// `settle` has passed since `wait`. True when the glasses did come off.
    public mutating func settled() -> Bool {
        guard state == .comingOff else { return false }
        state = .off
        return true
    }
}
