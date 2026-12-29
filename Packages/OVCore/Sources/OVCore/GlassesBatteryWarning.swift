// OpenVision OC - GlassesBatteryWarning.swift
// When to say that the glasses' battery is low (docs/fork/PLAN.md section 8): once below 15%, and again
// only after it has been charged.

public struct GlassesBatteryWarning: Sendable, Equatable {
    /// Below this, in percent, it warns.
    public static let threshold = 15
    /// From here on it may warn again. Higher than the threshold, so a level that wavers warns once.
    public static let recovered = 25

    private var level: Int?
    private var wasSaid = false

    public init() {}

    /// Takes the latest reading; nil when the glasses don't say.
    public mutating func update(_ level: Int?) {
        guard let level else { return }
        self.level = level
        if level >= Self.recovered { wasSaid = false }
    }

    /// The level to warn about, until `said`.
    public var due: Int? {
        guard !wasSaid, let level, level < Self.threshold else { return nil }
        return level
    }

    public mutating func said() { wasSaid = true }
}
