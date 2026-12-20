// OpenVision OC - ChatMessageShape.swift
// What a message was made of, for the log (docs/fork/DECISIONS.md 95): its role, where its text
// was read from, its blocks' types and lengths, and whether the gateway cut it short. Never its
// text. Roles and block types come from closed lists, so nothing the agent wrote reaches the log
// through them, and the app logs a shape as public.

/// A message's shape: no text, only types and lengths.
public struct ChatMessageShape: Sendable, Equatable, CustomStringConvertible {
    /// Where the message's text was read from.
    public enum Source: String, Sendable, Equatable {
        /// `openclawDisplayContent`, when it's a list: what OpenClaw's own readers show.
        case displayContent = "display"
        /// The message's `text` string.
        case text
        /// `content`, a string or a list of blocks.
        case content
        /// The message was a bare string.
        case string
        /// No text anywhere.
        case none
    }

    /// One block of `content` or `openclawDisplayContent`.
    public struct Block: Sendable, Equatable, CustomStringConvertible {
        /// One of `ChatMessageShape.blockTypes`, or `other`.
        public let type: String
        /// The length of its text or thinking; 0 for any other block.
        public let length: Int

        public init(type: String, length: Int) {
            self.type = ChatMessageShape.blockTypes.contains(type) ? type : "other"
            self.length = length
        }

        public var description: String {
            "\(type) \(length)"
        }
    }

    /// `content` or `openclawDisplayContent` as it arrived.
    public enum Parts: Sendable, Equatable, CustomStringConvertible {
        case missing
        case string(length: Int)
        case blocks([Block])
        /// Present, but neither a string nor a list.
        case other

        public var description: String {
            switch self {
            case .missing:
                "none"
            case let .string(length):
                "string \(length)"
            case let .blocks(blocks):
                "[" + blocks.map(\.description).joined(separator: ", ") + "]"
            case .other:
                "other"
            }
        }
    }

    /// The block types a shape names; any other is `other`.
    public static let blockTypes: Set<String> = [
        "text", "output_text", "input_text", "thinking", "redacted_thinking", "toolCall", "tool_use",
        "toolResult", "tool_result", "image", "input_image", "audio", "file"
    ]

    /// The roles a shape names; any other is `other`.
    public static let roles: Set<String> = ["user", "assistant", "system", "tool", "toolResult"]

    /// One of `roles`, `other`, or `none`.
    public let role: String
    public let source: Source
    public let content: Parts
    public let display: Parts
    /// `__openclaw.truncated`.
    public let isTruncated: Bool

    public init(role: String?, source: Source, content: Parts, display: Parts, isTruncated: Bool) {
        self.role = role.map { Self.roles.contains($0) ? $0 : "other" } ?? "none"
        self.source = source
        self.content = content
        self.display = display
        self.isTruncated = isTruncated
    }

    public var description: String {
        "role \(role), text from \(source.rawValue), content \(content), display \(display), "
            + "truncated \(isTruncated ? "yes" : "no")"
    }
}
