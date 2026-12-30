// OpenVision OC - GatewayClientRecovery.swift
// What GatewayClient does about replies and messages the live stream didn't show
// (docs/fork/DECISIONS.md 91 to 93):
// - a run that ended while the socket was down: its reply from chat.history, paged back to the
//   run's own turn and with each cut message fetched whole with chat.message.get, ported from
//   OpenClaw 2026.11.3's packages/gateway-client/src/run-recovery-text.ts (MIT; see
//   THIRD_PARTY_NOTICES.md);
// - the session's own messages, from session.message and from chat.history after a reconnect or a
//   history reset, each reported once and whole;
// - a run that ended with no text: its messages, or that it left none.
// Every look is a task tied to its socket, and checks after each await that the socket and the
// run are still the ones it started with.

import Foundation

extension GatewayClient {
    // MARK: Runs that ended unseen

    /// True for a followed run the live stream hasn't picked up or ended.
    func isUnresolved(_ runId: String) -> Bool {
        followedRuns.contains(runId) && reducer.currentRunId != runId && !reducer.hasEnded(runId)
    }

    /// True while `linkId` is the open socket.
    func isCurrent(_ linkId: Int) -> Bool {
        link?.id == linkId && link?.isOpen == true
    }

    /// `runId` isn't in flight. Unless the live stream has it, its reply is in `chat.history`, or it
    /// will be after the gateway writes it. A page that covers the whole run (nothing older, or the
    /// run's own turn in it) with nothing cut short settles it; otherwise page back through the
    /// history and fetch cut messages whole (docs/fork/DECISIONS.md 91).
    func resolve(_ runId: String, page: ChatHistoryPage, lastTry: Bool) {
        guard isUnresolved(runId) else { return }
        let all = ChatHistoryPage.replyMessages(of: runId, in: page.messages)
        let parts = all.filter { !$0.text.isBlank }
        // The run's turn comes before its messages: with it in the page, the whole run is.
        let turnSeen = page.messages.contains { $0.isTurn(of: runId) }
        let runSeen = turnSeen || !all.isEmpty
        guard !parts.contains(where: \.isTruncated), !page.hasMore || turnSeen else {
            startRecovery(runId, lastTry: lastTry)
            return
        }
        let outcome: GatewayRecoveryOutcome = if parts.isEmpty {
            runSeen ? .noReply : .notFound
        } else {
            .reply(ChatHistoryPage.joinReply(parts), shapes: parts.compactMap(\.shape), fetchedWhole: 0)
        }
        settle(runId, outcome: outcome, lastTry: lastTry)
    }

    private func startRecovery(_ runId: String, lastTry: Bool) {
        guard let link, link.isOpen, recoveringRuns.insert(runId).inserted else { return }
        let linkId = link.id
        link.tasks.append(Task { [weak self] in
            guard let self else { return }
            let outcome = await self.recover(runId, linkId: linkId)
            await self.recovered(runId, outcome: outcome, linkId: linkId, lastTry: lastTry)
        })
    }

    /// run-recovery-text.ts: pages of 200 back through the history, at most 10, in one session;
    /// the run's assistant messages, each id once, the cut ones fetched whole. Unlike
    /// run-recovery-text.ts, which pages until nothing older is left, it stops at the page that
    /// holds the run's own turn: nothing the run wrote is older than its turn, and a long session
    /// would otherwise run out of pages (docs/fork/DECISIONS.md 97).
    func recover(_ runId: String, linkId: Int) async -> GatewayRecoveryOutcome {
        var offset: Int?
        var sessionId: String?
        var pages: [[ChatMessage]] = []
        var turnSeen = false
        var complete = false
        for _ in 0..<Self.recoveryPageLimit {
            let page: ChatHistoryPage
            do {
                page = try await request(
                    GatewayMethod.chatHistory,
                    params: ChatHistoryParams(
                        sessionKey: configuration.sessionKey,
                        limit: Self.recoveryPageSize,
                        offset: offset
                    )
                )
            } catch {
                return isCurrent(linkId) ? .unavailable("history-request-failed") : .cancelled
            }
            guard isCurrent(linkId), isUnresolved(runId) else { return .cancelled }
            if let sessionId, page.sessionId != sessionId {
                return .unavailable("session-changed")
            }
            sessionId = page.sessionId ?? sessionId
            let replies = page.messages.filter { $0.isReply(of: runId) }
            pages.insert(replies, at: 0)
            let holdsTurn = page.messages.contains { $0.isTurn(of: runId) }
            // The run's turn, or any message of its own (a tool call has no text), proves it ran.
            turnSeen = turnSeen || !replies.isEmpty || holdsTurn
            guard page.hasMore, !holdsTurn else {
                complete = true
                break
            }
            guard let next = page.nextOffset, next > (offset ?? 0) else { break }
            offset = next
        }
        guard complete else { return .unavailable("history-limit-reached") }
        var parts: [ChatMessage] = []
        var fetched = 0
        for message in ChatHistoryPage.replyMessages(of: runId, in: Array(pages.joined())) where !message.text.isBlank {
            guard message.isTruncated else {
                parts.append(message)
                continue
            }
            guard let id = message.messageId else { return .unavailable("message-identity-unavailable") }
            let result: ChatMessageGetResult
            do {
                result = try await self.message(id: id)
            } catch {
                return isCurrent(linkId) ? .unavailable("history-request-failed") : .cancelled
            }
            guard isCurrent(linkId), isUnresolved(runId) else { return .cancelled }
            guard result.isOk, let whole = result.message, whole.messageId == id, whole.isReply(of: runId),
                  !whole.isTruncated
            else { return .unavailable("full-message-unavailable") }
            parts.append(whole)
            fetched += 1
        }
        guard !parts.isEmpty else { return turnSeen ? .noReply : .notFound }
        return .reply(ChatHistoryPage.joinReply(parts), shapes: parts.compactMap(\.shape), fetchedWhole: fetched)
    }

    private func recovered(_ runId: String, outcome: GatewayRecoveryOutcome, linkId: Int, lastTry: Bool) {
        recoveringRuns.remove(runId)
        guard isCurrent(linkId), isUnresolved(runId) else { return }
        settle(runId, outcome: outcome, lastTry: lastTry)
    }

    /// Ends the run with what the history holds. "Reply unavailable" only when the reply really
    /// can't be had: neither it nor the run's turn is in the history after the recheck, or
    /// run-recovery-text.ts gives a reason.
    private func settle(_ runId: String, outcome: GatewayRecoveryOutcome, lastTry: Bool) {
        switch outcome {
        case let .reply(text, shapes, fetchedWhole):
            let shape = ChatReplyShape(source: .history(shapes, fetchedWhole: fetchedWhole))
            finish(runId, outcome: .final, text: text, shape: shape)
        case let .unavailable(reason):
            unavailable(runId, reason: reason)
        case .notFound where lastTry:
            unavailable(runId, reason: "reply-not-found")
        case .noReply where lastTry:
            // The turn is there and nothing came of it: the run ended without a reply.
            finish(runId, outcome: .final, text: "", shape: ChatReplyShape(source: .history([], fetchedWhole: 0)))
            eventSink.yield(.reply(.unanswered(runId: runId)))
        case .notFound, .noReply:
            // `chat.history` reads the transcript before it looks for the run in flight, and the
            // reply may not be written yet: look once more (docs/fork/DECISIONS.md 47).
            scheduleRecheck(runId)
        case .cancelled:
            break
        }
    }

    private func unavailable(_ runId: String, reason: String) {
        finish(
            runId,
            outcome: .error(message: Self.replyUnavailable),
            text: "",
            shape: ChatReplyShape(source: .unavailable(reason: reason))
        )
    }

    private func scheduleRecheck(_ runId: String) {
        guard let link else { return }
        let clock = clock
        let id = link.id
        link.tasks.append(Task { [weak self] in
            do {
                try await clock.sleep(Self.recheckDelay)
            } catch {
                return
            }
            await self?.recheck(runId, linkId: id)
        })
    }

    private func recheck(_ runId: String, linkId: Int) {
        guard let link, link.id == linkId, link.isOpen, isUnresolved(runId) else { return }
        requestHistory(.recover(runId: runId, lastTry: true), link: link)
    }

    /// Ends a run the live stream didn't end, with its reply from history or as unavailable.
    func finish(_ runId: String, outcome: ChatStreamReducer.Outcome, text: String, shape: ChatReplyShape) {
        _ = reducer.reduce(.finished(runId: runId))
        followedRuns.removeAll { $0 == runId }
        eventSink.yield(.reply(.ended(runId: runId, outcome: outcome, text: text, shape: shape)))
    }

    // MARK: Runs that ended with no text

    /// Looks at the history once the gateway has had time to write the run's messages.
    func scheduleReplyLook(_ runId: String) {
        guard let link else { return }
        let clock = clock
        let id = link.id
        link.tasks.append(Task { [weak self] in
            do {
                try await clock.sleep(Self.recheckDelay)
            } catch {
                return
            }
            await self?.lookForReply(runId, linkId: id)
        })
    }

    private func lookForReply(_ runId: String, linkId: Int) {
        guard let link, link.id == linkId, link.isOpen else { return }
        requestHistory(.unanswered(runId: runId), link: link)
    }

    /// Reports the run's messages that weren't reported, or that it left none.
    func lookedForReply(_ runId: String, page: ChatHistoryPage) {
        let replies = ChatHistoryPage.replyMessages(of: runId, in: page.messages).filter { !$0.text.isBlank }
        guard !replies.isEmpty else {
            eventSink.yield(.reply(.unanswered(runId: runId)))
            return
        }
        for message in replies {
            report(message, runId: runId, messageId: message.messageId, seq: message.seq)
        }
    }

    // MARK: The session's messages

    func receivedSessionMessage(_ data: Data) {
        guard let event = try? decoder.decode(EventFrame<SessionMessageEvent>.self, from: data).payload,
              event.sessionKey == configuration.sessionKey, let message = event.message
        else { return }
        let seq = event.messageSeq ?? message.seq
        advanceMark(sessionId: event.sessionId, seq: seq)
        report(message, runId: event.runId ?? message.runId, messageId: event.messageId ?? message.messageId, seq: seq)
    }

    func receivedSessionsChanged(_ data: Data, link: GatewayLink) {
        guard let event = try? decoder.decode(EventFrame<SessionsChangedEvent>.self, from: data).payload,
              event.sessionKey == configuration.sessionKey, event.isHistoryReset
        else { return }
        requestHistory(.reconcile, link: link)
    }

    /// Reports the page's assistant messages after the mark. The first page of a launch only sets
    /// the mark, so old history never floods Chat. A page from another session (after a reset or
    /// `/new`) is new throughout: seq numbers are never compared across sessions. Messages of the
    /// runs in `skipping` are left out: those runs end with their whole reply, which holds them.
    func reconcile(_ page: ChatHistoryPage, skipping: Set<String> = []) {
        let newest = page.messages.compactMap(\.seq).max() ?? 0
        guard let mark = reconcileMark else {
            reconcileMark = GatewayReconcileMark(sessionId: page.sessionId, seq: newest)
            return
        }
        let sameSession = mark.sessionId == page.sessionId
        for message in page.messages where !(message.runId.map(skipping.contains) ?? false) {
            let isNew = !sameSession || (message.seq.map { $0 > mark.seq } ?? false)
            let isRetry = message.messageId.map { retryMessageIds.remove($0) != nil } ?? false
            if isNew || isRetry {
                report(message, runId: message.runId, messageId: message.messageId, seq: message.seq, wasMissed: true)
            }
        }
        reconcileMark = GatewayReconcileMark(
            sessionId: page.sessionId,
            seq: sameSession ? max(mark.seq, newest) : newest
        )
    }

    private func advanceMark(sessionId: String?, seq: Int?) {
        guard let seq else { return }
        if let mark = reconcileMark, mark.sessionId == sessionId {
            reconcileMark?.seq = max(mark.seq, seq)
        } else {
            reconcileMark = GatewayReconcileMark(sessionId: sessionId, seq: seq)
        }
    }

    /// Reports an assistant message with text once, by id: whole, fetched with `chat.message.get`
    /// when it was cut short (its default limit is 1,000,000 characters), or marked incomplete if
    /// that fails. Never as if a cut message were whole.
    func report(_ message: ChatMessage, runId: String?, messageId: String?, seq: Int?, wasMissed: Bool = false) {
        guard message.role == "assistant", !message.isStreamSegment, !message.text.isBlank else { return }
        if let messageId {
            guard !reportedMessageIds.contains(messageId) else { return }
            reportedMessageIds.append(messageId)
            if reportedMessageIds.count > Self.reportedMessageLimit {
                reportedMessageIds.removeFirst(reportedMessageIds.count - Self.reportedMessageLimit)
            }
        }
        guard message.isTruncated, let messageId, let link, link.isOpen else {
            eventSink.yield(.reply(.sessionMessage(ChatSessionMessage(
                messageId: messageId,
                runId: runId,
                seq: seq,
                text: message.text,
                isIncomplete: message.isTruncated,
                wasMissed: wasMissed,
                shape: message.shape
            ))))
            return
        }
        let linkId = link.id
        link.tasks.append(Task { [weak self] in
            await self?.fetchWhole(
                message, runId: runId, messageId: messageId, seq: seq, wasMissed: wasMissed, linkId: linkId
            )
        })
    }

    private func fetchWhole(
        _ message: ChatMessage, runId: String?, messageId: String, seq: Int?, wasMissed: Bool, linkId: Int
    ) async {
        let result = try? await self.message(id: messageId)
        guard isCurrent(linkId) else {
            // The socket went first: the next reconcile reports it.
            reportedMessageIds.removeAll { $0 == messageId }
            retryMessageIds.insert(messageId)
            return
        }
        let found: ChatSessionMessage
        if let result, result.isOk, let whole = result.message, whole.messageId == messageId, !whole.isTruncated {
            found = ChatSessionMessage(
                messageId: messageId,
                runId: runId,
                seq: seq,
                text: whole.text,
                wasFetchedWhole: true,
                wasMissed: wasMissed,
                shape: whole.shape
            )
        } else {
            found = ChatSessionMessage(
                messageId: messageId,
                runId: runId,
                seq: seq,
                text: message.text,
                isIncomplete: true,
                wasMissed: wasMissed,
                shape: message.shape
            )
        }
        eventSink.yield(.reply(.sessionMessage(found)))
    }
}

extension String {
    /// True when there's nothing but white space.
    var isBlank: Bool {
        allSatisfy(\.isWhitespace)
    }
}
