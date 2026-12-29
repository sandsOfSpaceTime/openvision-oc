// OpenVision OC - AudioRestartPolicy.swift
// When Pocket mode's audio engine is started again (docs/fork/PLAN.md section 7;
// docs/fork/DECISIONS.md 106 and 107). Starting an engine with voice processing sets off route
// notifications of its own, so a notification alone never restarts it: only a device that really
// changed, or an engine that stopped. A few quick restarts on one route are the limit; then the engine
// runs without voice processing, and if that doesn't hold either, listening ends and says so. What voice
// processing's own start does to the glasses' route isn't a failure (docs/fork/DECISIONS.md 120). No
// clock and no I/O.

/// Decides what to do about the audio engine once the route has settled.
public struct AudioRestartPolicy: Sendable {
    /// The input and output in use, by the system's ids. Never logged.
    public struct Devices: Hashable, Sendable {
        public var input: String?
        public var output: String?

        public init(input: String?, output: String?) {
            self.input = input
            self.output = output
        }
    }

    /// The engine and the route as they are now.
    public struct Reading: Sendable {
        public var devices: Devices
        /// It runs, and the microphone's sound arrives.
        public var isRunning: Bool
        /// The engine is still there, and the input has the format it was built for.
        public var canStartAgain: Bool

        public init(devices: Devices, isRunning: Bool, canStartAgain: Bool) {
            self.devices = devices
            self.isRunning = isRunning
            self.canStartAgain = canStartAgain
        }
    }

    public enum Decision: Equatable, Sendable {
        case keep
        /// Start the same engine: voice processing isn't set up afresh, so the route stays quiet.
        case startAgain
        case rebuild(voiceProcessing: Bool)
        /// The microphone doesn't stay on.
        case giveUp
    }

    /// Restarts on one route within `window`, with voice processing and then again without it.
    public static let limit = 3
    public static let window = Duration.seconds(10)
    /// After running without voice processing for this long on one route, try it again.
    public static let voiceProcessingRetries: [Duration] = [.seconds(5), .seconds(20), .seconds(60)]

    /// Starts of the same engine, within `window`, after voice processing's own start stopped it. They don't
    /// count as restarts, up to this many.
    public static let ownLimit = 3
    /// How long a microphone that can't be opened yet gets, each time within `window`.
    public static let microphoneWaits: [Duration] = [.milliseconds(500), .milliseconds(1_500)]

    private struct Route {
        /// When it was restarted with voice processing allowed, and without.
        var restarts: [Duration] = []
        var plainRestarts: [Duration] = []
        /// After voice processing's own start.
        var ownRestarts: [Duration] = []
        /// Voice processing didn't hold here.
        var isPlain = false
        var hasStartedAgain = false
        var retries = 0

        mutating func prune(at now: Duration) {
            restarts.removeAll { now - $0 >= AudioRestartPolicy.window }
            plainRestarts.removeAll { now - $0 >= AudioRestartPolicy.window }
            ownRestarts.removeAll { now - $0 >= AudioRestartPolicy.window }
            if restarts.isEmpty, plainRestarts.isEmpty { hasStartedAgain = false }
        }
    }

    private var routes: [Devices: Route] = [:]
    /// The devices once the route had settled. Not those at the start: voice processing makes the
    /// route flicker while it starts.
    private var settled: Devices?
    private var waits: [Duration] = []

    public init() {}

    /// What to do now. Call it once the route has settled, or has taken too long to. `afterOwnStart` when
    /// voice processing's own start has just moved the route and back.
    public mutating func decide(_ reading: Reading, at now: Duration, afterOwnStart: Bool = false) -> Decision {
        let hasChanged = settled.map { $0 != reading.devices } ?? false
        settled = reading.devices
        var route = routes[reading.devices] ?? Route()
        defer { routes[reading.devices] = route }
        route.prune(at: now)
        if hasChanged, route.restarts.isEmpty, route.plainRestarts.isEmpty {
            // Really another device, not a route that flaps: everything may be tried again.
            route = Route()
        }
        guard hasChanged || !reading.isRunning else { return .keep }
        if afterOwnStart, !hasChanged, route.ownRestarts.count < Self.ownLimit {
            route.ownRestarts.append(now)
            return reading.canStartAgain ? .startAgain : .rebuild(voiceProcessing: true)
        }

        if !route.isPlain, route.restarts.count < Self.limit {
            route.restarts.append(now)
            if !hasChanged, reading.canStartAgain, !route.hasStartedAgain {
                route.hasStartedAgain = true
                return .startAgain
            }
            return .rebuild(voiceProcessing: true)
        }
        if route.isPlain, reading.isRunning {
            // A route that flaps: the engine follows it by itself.
            return .keep
        }
        route.isPlain = true
        guard route.plainRestarts.count < Self.limit else { return .giveUp }
        route.plainRestarts.append(now)
        return .rebuild(voiceProcessing: false)
    }

    /// How long to wait before trying voice processing again, when the engine runs without it. Nil once
    /// it was tried often enough on this route.
    public mutating func nextVoiceProcessingRetry() -> Duration? {
        guard let settled, let route = routes[settled], route.retries < Self.voiceProcessingRetries.count else {
            return nil
        }
        routes[settled]?.retries += 1
        return Self.voiceProcessingRetries[route.retries]
    }

    /// How long to wait before the same start again, when the microphone couldn't be opened: right after a
    /// route change it isn't ready. Nil once it had its chances.
    public mutating func waitForMicrophone(at now: Duration) -> Duration? {
        waits.removeAll { now - $0 >= Self.window }
        guard waits.count < Self.microphoneWaits.count else { return nil }
        waits.append(now)
        return Self.microphoneWaits[waits.count - 1]
    }

    /// The microphone didn't open with voice processing here, however long it waited.
    public mutating func voiceProcessingFailed(on devices: Devices) {
        routes[devices, default: Route()].isPlain = true
    }

    /// Voice processing works on this route.
    public mutating func voiceProcessingHolds() {
        guard let settled else { return }
        routes[settled]?.isPlain = false
    }
}
