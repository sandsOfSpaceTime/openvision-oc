// OpenVision OC - ChatTurn.swift
// One spoken request (docs/fork/PLAN.md section 6): every send of the same utterance carries the
// same idempotency key, so a retry after a lost acknowledgement never runs the request twice.

import Foundation

/// One utterance. Make a new turn for each utterance, and send the same `params` to retry it.
public struct ChatTurn: Sendable, Equatable {
    /// The params for the first send and every retry: one idempotency key for the utterance.
    public let params: ChatSendParams

    /// A new utterance, with a fresh idempotency key.
    public init(
        sessionKey: String,
        message: String,
        attachments: [ChatAttachment]? = nil,
        fastMode: ChatFastMode? = nil,
        queueMode: ChatQueueMode? = nil,
        workContext: ChatWorkContext? = nil
    ) {
        params = ChatSendParams(
            sessionKey: sessionKey,
            message: message,
            idempotencyKey: UUID().uuidString.lowercased(),
            attachments: attachments,
            fastMode: fastMode,
            queueMode: queueMode,
            workContext: workContext
        )
    }
}
