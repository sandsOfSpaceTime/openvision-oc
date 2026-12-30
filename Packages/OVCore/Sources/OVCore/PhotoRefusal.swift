// OpenVision OC - PhotoRefusal.swift
// Why the glasses refused a photo, as far as the app can know (docs/fork/DECISIONS.md 133). The toolkit
// has one error for heat, power and battery, "device health critical", and doesn't say which it was, so
// the glasses' own readings have to. Pure: the app reads them and carries out the second try.

/// A photo refused with "device health critical".
public struct PhotoRefusal: Sendable, Equatable {
    public enum Reason: Sendable, Equatable {
        case heat
        case battery
        /// The glasses aren't hot and their battery isn't low.
        case neither
        /// Not enough readings to say.
        case unknown
    }

    /// At this percentage or less, the battery is the reason.
    public static let lowBattery = 10

    /// Nil when the glasses don't say, or are only warm.
    public let isHot: Bool?
    /// Percent.
    public let battery: Int?
    /// The session was the last photo's, resumed.
    public let wasResumed: Bool

    public init(isHot: Bool?, battery: Int?, wasResumed: Bool = false) {
        self.isHot = isHot
        self.battery = battery
        self.wasResumed = wasResumed
    }

    public var reason: Reason {
        if isHot == true { return .heat }
        if let battery, battery <= Self.lowBattery { return .battery }
        return isHot == false && battery != nil ? .neither : .unknown
    }

    /// Whether one more try, in a new session, is worth it: the refusal has no known reason, and the
    /// session wasn't new.
    public var triesAgain: Bool {
        switch reason {
        case .heat, .battery: false
        case .neither, .unknown: wasResumed
        }
    }
}
