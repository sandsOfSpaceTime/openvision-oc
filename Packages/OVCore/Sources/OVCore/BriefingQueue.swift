// OpenVision OC - BriefingQueue.swift
// Messages from your agent that you didn't ask for, such as the morning brief, until Pocket mode can speak
// them (docs/fork/DECISIONS.md 136). They hold your day, so they are spoken only where nobody else hears
// them, and never over you or a reply. One that waits too long is dropped here: Chat and History have it.
// No clock and no I/O: times come in with each call.

/// The newest few messages, oldest first.
public struct BriefingQueue: Sendable, Equatable {
    public struct Message: Sendable, Equatable {
        public let text: String
        /// When it came, or the earliest it can have been sent.
        public let arrived: Duration

        public init(text: String, arrived: Duration) {
            self.text = text
            self.arrived = arrived
        }
    }

    /// What a message waits for.
    public enum Wait: String, Sendable, Equatable {
        case connection = "the connection"
        case turn = "the end of your turn"
        case quiet = "quiet"
        case output = "the glasses or another headset"
        case worn = "the glasses to say that they're worn"
    }

    /// Pocket mode at one moment.
    public struct Moment: Sendable, Equatable {
        public var isConnected: Bool
        /// Armed: no request, reply or follow-up.
        public var isArmed: Bool
        /// Neither you nor the app speaks.
        public var isQuiet: Bool
        /// Sound goes to the glasses or another headset, not to a loudspeaker.
        public var isPrivate: Bool
        /// Nil when the glasses don't say.
        public var isWorn: Bool?

        public init(isConnected: Bool, isArmed: Bool, isQuiet: Bool, isPrivate: Bool, isWorn: Bool?) {
            self.isConnected = isConnected
            self.isArmed = isArmed
            self.isQuiet = isQuiet
            self.isPrivate = isPrivate
            self.isWorn = isWorn
        }

        /// Nil when a message can be spoken now.
        public var wait: Wait? {
            if !isConnected { return .connection }
            if !isArmed { return .turn }
            if !isPrivate { return .output }
            if isWorn != true { return .worn }
            return isQuiet ? nil : .quiet
        }
    }

    /// More than this at once would be a monologue: the oldest go.
    public static let limit = 3
    /// After this long a message is old news.
    public static let patience = Duration.seconds(600)

    private var messages: [Message] = []

    public init() {}

    public var count: Int { messages.count }
    public var isEmpty: Bool { messages.isEmpty }

    /// Returns how many older messages made room for it.
    @discardableResult
    public mutating func add(_ message: Message) -> Int {
        messages.append(message)
        let extra = max(0, messages.count - Self.limit)
        messages.removeFirst(extra)
        return extra
    }

    /// The next message to speak, which leaves the queue.
    public mutating func next() -> Message? {
        messages.isEmpty ? nil : messages.removeFirst()
    }

    /// One that was cut before its end comes first again. It is as old as it was.
    public mutating func putBack(_ message: Message) {
        guard messages.count < Self.limit else { return }
        messages.insert(message, at: 0)
    }

    /// Drops the messages that have waited too long, and returns how many.
    @discardableResult
    public mutating func dropLate(at time: Duration) -> Int {
        let before = messages.count
        messages.removeAll { time - $0.arrived >= Self.patience }
        return before - messages.count
    }
}
