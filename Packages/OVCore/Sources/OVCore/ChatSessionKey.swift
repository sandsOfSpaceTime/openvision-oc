// OpenVision OC - ChatSessionKey.swift
// The chat session setting (docs/fork/PLAN.md section 6). The gateway names sessions
// "agent:<agent>:<name>" in lowercase and puts that name on every chat event, and ChatStreamReducer
// ignores other sessions' events, so a key in any other form would lose every reply.

import Foundation

public enum ChatSessionKey {
    /// `text` as the gateway writes it, or nil when it isn't "agent:<agent>:<name>". An empty text
    /// is the default, `agent:main:glasses`.
    public static func normalized(_ text: String) -> String? {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return GatewayClient.defaultSessionKey }
        guard !key.unicodeScalars.contains(where: CharacterSet.whitespacesAndNewlines.contains) else { return nil }
        let parts = key.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count >= 3, parts[0] == "agent", parts.allSatisfy({ !$0.isEmpty }) else { return nil }
        return key
    }
}
