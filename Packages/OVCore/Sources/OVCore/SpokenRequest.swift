// OpenVision OC - SpokenRequest.swift
// The tag that tells the agent a request was spoken (docs/fork/DECISIONS.md 105). Chat and voice
// share one OpenClaw session, so the rules for spoken answers (docs/fork/openclaw/glasses-voice)
// apply only to messages that start with it. The gateway keeps the tag in the session's history;
// the app never shows it.

public enum SpokenRequest {
    public static let tag = "[voice]"

    /// `request` as it is sent.
    public static func tagged(_ request: String) -> String {
        tag + " " + request
    }

    /// Your message as it is shown: without the tag, if it starts with one.
    public static func untagged(_ message: String) -> String {
        guard message.hasPrefix(tag) else { return message }
        return String(message.dropFirst(tag.count).drop(while: \.isWhitespace))
    }
}
