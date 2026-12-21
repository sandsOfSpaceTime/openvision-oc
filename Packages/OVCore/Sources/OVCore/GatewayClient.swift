// OpenVision OC - GatewayClient.swift
// The app's connection to its OpenClaw gateway (docs/fork/PLAN.md sections 6 and 11): the
// challenge, connect and hello-ok; ticks; backoff and reconnect; pairing; chat.send, chat events
// through ChatStreamReducer, sessions.messages.subscribe and chat.history after each connect, and
// chat.abort. Finding replies and messages the live stream didn't show is in
// GatewayClientRecovery.swift. Ported from OpenClaw
// 2026.11.3's packages/gateway-client/src/protocol-client.ts, client.ts, timeouts.ts and
// pending-request.ts, and OpenClawKit's GatewayChannel.swift (MIT; see THIRD_PARTY_NOTICES.md).
// Where they differ, the TypeScript client wins (docs/fork/DECISIONS.md 45). Its types are in
// GatewayClientTypes.swift.

import Foundation

/// One operator connection to the gateway, following one chat session.
///
/// Call `start()` to connect with the stored device token, or `pair(gatewayToken:)` to pair with
/// the gateway's shared token, which is kept in memory only. Read `events` for state changes,
/// replies and socket closes. Only `retry` errors reconnect by themselves; see `State`.
///
/// Each socket has one reader and one writer task, so frames are handled and sent in order, and
/// every frame is handled on the actor without suspending.
public actor GatewayClient {
    // MARK: Constants

    /// The glasses' own chat session; the gateway creates it on first use.
    public static let defaultSessionKey = "agent:main:glasses"
    /// How long to wait for `connect.challenge` once the socket opens.
    public static let challengeTimeout = Duration.seconds(30)
    /// How long to wait for hello-ok once `connect` is sent.
    public static let helloTimeout = Duration.seconds(30)
    /// How long a request waits for its reply.
    public static let requestTimeout = Duration.seconds(30)
    /// How often to reconnect while waiting for approval with polling on.
    public static let approvalPollInterval = Duration.seconds(3)
    /// How long to wait before looking once more for a run that was neither in flight nor in
    /// `chat.history`.
    public static let recheckDelay = Duration.seconds(2)
    /// The error text of a run whose reply couldn't be found after a drop.
    public static let replyUnavailable = "reply unavailable"
    /// The connection's name for its session-message subscription, so renewing it replaces it.
    public static let sessionSubscriptionId = "openvision-oc"
    /// How many messages each page of a reply recovery reads, and how many pages at most
    /// (run-recovery-text.ts).
    public static let recoveryPageSize = 200
    public static let recoveryPageLimit = 10
    /// How many reported message ids to remember, so each session message is reported once.
    static let reportedMessageLimit = 500

    // MARK: Dependencies

    let configuration: Configuration
    private let identity: DeviceIdentity
    private let tokenStore: any DeviceTokenStore
    private let transport: any GatewayTransport
    let clock: GatewayClock
    private var random: JitterSource
    private let encoder = GatewayJSON.encoder()
    let decoder = GatewayJSON.decoder()

    /// State changes, replies and socket closes, in order.
    public nonisolated let events: AsyncStream<Event>
    nonisolated let eventSink: AsyncStream<Event>.Continuation

    public private(set) var state: State = .idle

    // MARK: Connection state

    /// From `start()` or `pair(gatewayToken:)` until `stop()` or a refusal that needs you.
    private var isRunning = false
    /// The shared gateway token while pairing. Memory only; wiped on hello-ok and on any stop.
    private var gatewayToken: String?
    private var deviceToken: DeviceToken?
    private var backoff = Backoff()
    var link: GatewayLink?
    private var linkCount = 0
    /// A pending reconnect or approval poll, and the ticket that keeps only the newest one.
    private var scheduledConnect: Task<Void, Never>?
    private var connectTicket = 0
    private var approvalPolling = false
    private var approvalRequestId: String?
    private var requestCount = 0
    private var pending: [String: GatewayPendingRequest] = [:]
    /// Store writes run one after another, in the order they were asked for.
    private var storeWrites: Task<Void, Never>?

    // MARK: Chat state

    // Internal, not private, for GatewayClientRecovery.swift.
    var reducer: ChatStreamReducer
    /// Runs this client expects a reply from and hasn't seen end, oldest first.
    var followedRuns: [String] = []
    private var baselineRequested = false
    /// Runs whose reply is being looked for through `chat.history`, one look each at a time.
    var recoveringRuns: Set<String> = []
    /// Session messages reported or being fetched whole, oldest first, at most
    /// `reportedMessageLimit`.
    var reportedMessageIds: [String] = []
    /// Messages whose whole fetch the socket cut short: the next reconcile reports them.
    var retryMessageIds: Set<String> = []
    /// Where the next reconcile starts; nil until the first `chat.history` of this launch.
    var reconcileMark: GatewayReconcileMark?

    /// - Parameters:
    ///   - clock: what every timeout and delay sleeps on. Tests pass one they advance by hand.
    ///   - random: the jitter source for reconnect delays.
    public init(
        configuration: Configuration,
        identity: DeviceIdentity,
        tokenStore: any DeviceTokenStore,
        transport: any GatewayTransport,
        clock: some Clock<Duration> = ContinuousClock(),
        random: some RandomNumberGenerator & Sendable = SystemRandomNumberGenerator()
    ) {
        self.configuration = configuration
        self.identity = identity
        self.tokenStore = tokenStore
        self.transport = transport
        self.clock = GatewayClock(clock)
        self.random = JitterSource(base: random)
        (events, eventSink) = AsyncStream.makeStream(of: Event.self, bufferingPolicy: .unbounded)
        reducer = ChatStreamReducer(sessionKey: configuration.sessionKey)
    }

    deinit {
        eventSink.finish()
    }

    // MARK: Lifecycle

    /// Connects with the stored device token. Without one, the state becomes `pairAgain`.
    /// Rethrows the store's error.
    public func start() async throws {
        guard !isRunning else { return }
        let stored = try await tokenStore.loadDeviceToken()
        guard !isRunning else { return }
        guard let stored else {
            setState(.pairAgain)
            return
        }
        deviceToken = stored
        gatewayToken = nil
        begin()
    }

    /// Pairs with the gateway's shared token: connects with `auth.token` until hello-ok brings a
    /// device token. The shared token stays in memory and is wiped on hello-ok or any stop.
    public func pair(gatewayToken token: String) {
        if let link {
            close(link, code: GatewayCloseCode.normal, reason: "pairing")
        }
        gatewayToken = token
        approvalRequestId = nil
        begin()
    }

    /// Turns approval polling on or off. While on and waiting for approval, the client connects
    /// every 3 s; the app turns it on while the waiting screen is in the foreground. Turning it on
    /// after a replaced request acknowledges the new request and polls for it.
    public func setApprovalPolling(_ isOn: Bool) {
        approvalPolling = isOn
        guard case let .waitingForApproval(requestId, replaced) = state else { return }
        guard isOn else {
            cancelScheduledConnect()
            return
        }
        if replaced {
            setState(.waitingForApproval(requestId: requestId, replaced: false))
        }
        if link == nil, scheduledConnect == nil {
            scheduleConnect(after: Self.approvalPollInterval)
        }
    }

    /// Connects now instead of waiting out a reconnect delay or the next approval poll.
    public func reconnectNow() {
        guard isRunning, link == nil else { return }
        scheduleConnect(after: nil)
    }

    /// The network is back after an outage: connects now. A socket from before the outage is closed
    /// first with 4000, because it can look open until the tick timeout although nothing arrives on
    /// it. Runs in flight are found again after the connect, as after any drop. Does nothing while
    /// stopped, or while waiting for approval with polling off.
    public func networkReturned() {
        guard isRunning else { return }
        if let link {
            close(link, code: GatewayCloseCode.reconnect, reason: "network returned")
        }
        if case .waitingForApproval = state, !approvalPolling {
            return
        }
        scheduleConnect(after: nil)
    }

    /// Closes the socket with 1000 and stops reconnecting. Pending requests fail with
    /// `connectionLost`. The shared token is wiped; the device token stays stored.
    public func stop() {
        isRunning = false
        cancelScheduledConnect()
        gatewayToken = nil
        approvalPolling = false
        approvalRequestId = nil
        if let link {
            close(link, code: GatewayCloseCode.normal, reason: "client stop")
        }
        setState(.idle)
    }

    /// Waits until every device token write asked for so far has finished, such as the save after
    /// hello-ok. Call it before quitting.
    public func storeWritesFinished() async {
        await storeWrites?.value
    }

    // MARK: Requests

    /// Sends one turn. To retry after `connectionLost` or `timedOut`, send the same turn again: its
    /// idempotency key makes the gateway run it once. A message that is only a stop word comes back
    /// `.stopped`: the gateway aborted the session's runs and started none.
    public func send(_ turn: ChatTurn) async throws(GatewayClientError) -> ChatSendReply {
        let reply: ChatSendReply = try await request(GatewayMethod.chatSend, params: turn.params)
        if case let .accepted(ack) = reply {
            acknowledged(ack)
        }
        return reply
    }

    /// Stops a run, or every run in the session when `runId` is nil.
    public func abort(runId: String? = nil) async throws(GatewayClientError) -> ChatAbortResult {
        try await request(
            GatewayMethod.chatAbort,
            params: ChatAbortParams(sessionKey: configuration.sessionKey, runId: runId)
        )
    }

    public func history(limit: Int? = nil, offset: Int? = nil) async throws(GatewayClientError) -> ChatHistoryPage {
        try await request(
            GatewayMethod.chatHistory,
            params: ChatHistoryParams(sessionKey: configuration.sessionKey, limit: limit, offset: offset)
        )
    }

    /// One stored message of the session, whole: `chat.history` cuts each at 8,000 characters.
    public func message(id messageId: String) async throws(GatewayClientError) -> ChatMessageGetResult {
        try await request(
            GatewayMethod.chatMessageGet,
            params: ChatMessageGetParams(sessionKey: configuration.sessionKey, messageId: messageId)
        )
    }

    // MARK: For tests

    /// True while a reconnect or an approval poll is scheduled.
    var hasScheduledConnect: Bool {
        scheduledConnect != nil
    }

    /// True while the shared gateway token is held.
    var holdsGatewayToken: Bool {
        gatewayToken != nil
    }
}

// MARK: - Requests

extension GatewayClient {
    func request<Params: Encodable & Sendable, Payload: Decodable & Sendable>(
        _ method: String,
        params: Params
    ) async throws(GatewayClientError) -> Payload {
        guard let link, case let .open(hello) = link.phase else { throw .notConnected }
        let id = nextRequestId(method)
        guard let text = encode(RequestFrame(id: id, method: method, params: params)) else {
            throw .encodingFailed
        }
        let size = text.utf8.count
        guard size <= hello.policy.maxPayload else {
            throw .payloadTooLarge(bytes: size, limit: hello.policy.maxPayload)
        }
        let data: Data
        do {
            data = try await withCheckedThrowingContinuation { continuation in
                pending[id] = GatewayPendingRequest(
                    linkId: link.id,
                    waiter: .caller(continuation),
                    timeout: startTimeout(requestId: id)
                )
                link.outbox.yield(text)
            }
        } catch let error as GatewayClientError {
            throw error
        } catch {
            throw .connectionLost
        }
        let frame: ResponseFrame<Payload>
        do {
            frame = try decoder.decode(ResponseFrame<Payload>.self, from: data)
        } catch {
            throw .invalidResponse
        }
        if frame.isOk, let payload = frame.payload {
            return payload
        }
        if let error = frame.error {
            throw .requestFailed(code: error.code, message: error.message)
        }
        throw .invalidResponse
    }

    func nextRequestId(_ method: String) -> String {
        requestCount += 1
        return "\(method)-\(requestCount)"
    }

    func encode<Params>(_ frame: RequestFrame<Params>) -> String? {
        guard let data = try? encoder.encode(frame) else { return nil }
        return String(bytes: data, encoding: .utf8)
    }

    func startTimeout(requestId: String) -> Task<Void, Never> {
        let clock = clock
        return Task { [weak self] in
            do {
                try await clock.sleep(Self.requestTimeout)
            } catch {
                return
            }
            await self?.requestTimedOut(requestId)
        }
    }

    private func requestTimedOut(_ id: String) {
        guard let request = pending.removeValue(forKey: id) else { return }
        switch request.waiter {
        case let .caller(continuation):
            continuation.resume(throwing: GatewayClientError.timedOut)
        case let .history(purpose):
            if case .baseline = purpose {
                baselineRequested = false
            }
        case .subscription:
            eventSink.yield(.subscriptionFailed(code: "timeout"))
            if let link, link.id == request.linkId, link.isOpen {
                requestHistory(.connected, link: link)
            }
        }
    }
}

// MARK: - Connecting

extension GatewayClient {
    private func begin() {
        isRunning = true
        backoff.reset()
        scheduleConnect(after: nil)
    }

    /// Connects after `delay`, replacing any connect already scheduled.
    private func scheduleConnect(after delay: Duration?) {
        scheduledConnect?.cancel()
        connectTicket += 1
        let ticket = connectTicket
        let clock = clock
        scheduledConnect = Task { [weak self] in
            if let delay {
                do {
                    try await clock.sleep(delay)
                } catch {
                    return
                }
            }
            await self?.connect(ticket: ticket)
        }
    }

    private func cancelScheduledConnect() {
        scheduledConnect?.cancel()
        scheduledConnect = nil
        connectTicket += 1
    }

    private func connect(ticket: Int) async {
        guard isRunning, ticket == connectTicket, link == nil else { return }
        scheduledConnect = nil
        if case .waitingForApproval = state {
            // A poll: the waiting screen stays.
        } else {
            setState(.connecting)
        }
        let socket: any GatewaySocket
        do {
            socket = try await transport.open(configuration.url)
        } catch {
            guard isRunning, ticket == connectTicket, link == nil else { return }
            let closed = error as? GatewaySocketClosed
            eventSink.yield(.closed(
                code: closed?.code ?? GatewaySocketClosed.abnormalClosure,
                reason: closed?.reason ?? "could not open the socket"
            ))
            connectionLost()
            return
        }
        guard isRunning, ticket == connectTicket, link == nil else {
            await socket.close(code: GatewayCloseCode.normal, reason: "client stop")
            return
        }
        attach(socket)
    }

    private func attach(_ socket: any GatewaySocket) {
        linkCount += 1
        let id = linkCount
        let (outbound, outbox) = AsyncStream.makeStream(of: String.self, bufferingPolicy: .unbounded)
        let link = GatewayLink(id: id, socket: socket, outbox: outbox, openedAt: clock.elapsed())
        self.link = link
        link.reader = Task { [weak self] in
            while true {
                let text: String
                do {
                    text = try await socket.receive()
                } catch {
                    let closed = error as? GatewaySocketClosed
                        ?? GatewaySocketClosed(code: GatewaySocketClosed.abnormalClosure, reason: "")
                    await self?.socketClosed(closed, linkId: id)
                    return
                }
                guard let self else { return }
                await self.received(text, linkId: id)
            }
        }
        link.writer = Task { [weak self] in
            for await text in outbound {
                do {
                    try await socket.send(text)
                } catch {
                    await self?.sendFailed(linkId: id)
                    return
                }
            }
        }
        link.deadline = deadline(Self.challengeTimeout, linkId: id) { client, link in
            client.close(link, code: GatewayCloseCode.policyViolation, reason: "connect challenge timeout")
            client.connectionLost()
        }
    }

    /// Runs `expired` on the actor after `duration`, unless the link is gone or the task cancelled.
    private func deadline(
        _ duration: Duration,
        linkId: Int,
        expired: @escaping @Sendable (isolated GatewayClient, GatewayLink) -> Void
    ) -> Task<Void, Never> {
        let clock = clock
        return Task { [weak self] in
            do {
                try await clock.sleep(duration)
            } catch {
                return
            }
            await self?.deadlinePassed(linkId: linkId, expired: expired)
        }
    }

    private func deadlinePassed(linkId: Int, expired: (isolated GatewayClient, GatewayLink) -> Void) {
        guard let link, link.id == linkId else { return }
        expired(self, link)
    }
}

// MARK: - Receiving

extension GatewayClient {
    private func received(_ text: String, linkId: Int) {
        guard let link, link.id == linkId else { return }
        link.lastActivity = clock.elapsed()
        let data = Data(text.utf8)
        guard let header = try? decoder.decode(FrameHeader.self, from: data) else { return }
        switch header.type {
        case "event":
            receivedEvent(data, link: link)
        case "res":
            if let id = header.id {
                receivedResponse(data, id: id, link: link)
            }
        default:
            break
        }
    }

    private func receivedEvent(_ data: Data, link: GatewayLink) {
        guard let envelope = try? decoder.decode(GatewayEventEnvelope.self, from: data) else { return }
        if let seq = envelope.seq {
            if let last = link.lastSeq, seq > last + 1 {
                // Frames were dropped. A run's last event still counts; then a fresh socket starts
                // again from a snapshot, as the reference client does.
                if envelope.event == GatewayEventName.chat, link.isOpen,
                   let event = chatEvent(data), event.kind.endsRun {
                    apply(event)
                }
                close(link, code: GatewayCloseCode.reconnect, reason: "event sequence gap")
                connectionLost()
                return
            }
            link.lastSeq = seq
        }
        switch envelope.event {
        case GatewayEventName.connectChallenge:
            receivedChallenge(data, link: link)
        case GatewayEventName.chat:
            if link.isOpen, let event = chatEvent(data) {
                apply(event)
            }
        case GatewayEventName.sessionMessage:
            if link.isOpen {
                receivedSessionMessage(data)
            }
        case GatewayEventName.sessionsChanged:
            if link.isOpen {
                receivedSessionsChanged(data, link: link)
            }
        default:
            // Ticks and everything else only show the link is alive.
            break
        }
    }

    private func receivedChallenge(_ data: Data, link: GatewayLink) {
        guard case .awaitingChallenge = link.phase else { return }
        link.deadline?.cancel()
        guard let challenge = try? decoder.decode(EventFrame<ConnectChallenge>.self, from: data).payload,
              !challenge.nonce.isEmpty
        else {
            close(link, code: GatewayCloseCode.policyViolation, reason: "connect challenge missing nonce")
            connectionLost()
            return
        }
        let params: ConnectParams
        do {
            params = try ConnectParams.operatorClient(
                identity: identity,
                challenge: challenge,
                gatewayToken: gatewayToken,
                deviceToken: gatewayToken == nil ? deviceToken?.token : nil,
                appVersion: configuration.appVersion,
                timeZone: configuration.timeZone
            )
        } catch {
            close(link, code: GatewayCloseCode.policyViolation, reason: "connect signing failed")
            connectionLost()
            return
        }
        let id = nextRequestId(GatewayMethod.connect)
        guard let text = encode(RequestFrame(id: id, method: GatewayMethod.connect, params: params)) else {
            close(link, code: GatewayCloseCode.policyViolation, reason: "connect encoding failed")
            connectionLost()
            return
        }
        link.phase = .awaitingHello(requestId: id)
        link.outbox.yield(text)
        link.deadline = deadline(Self.helloTimeout, linkId: link.id) { client, link in
            client.close(link, code: GatewayCloseCode.reconnect, reason: "connect timeout")
            client.connectionLost()
        }
    }

    private func receivedResponse(_ data: Data, id: String, link: GatewayLink) {
        if case let .awaitingHello(connectId) = link.phase, id == connectId {
            receivedHello(data, link: link)
            return
        }
        guard let request = pending.removeValue(forKey: id) else { return }
        request.timeout.cancel()
        switch request.waiter {
        case let .caller(continuation):
            continuation.resume(returning: data)
        case let .history(purpose):
            receivedHistory(data, purpose: purpose)
        case .subscription:
            receivedSubscription(data, link: link)
        }
    }

    private func receivedHello(_ data: Data, link: GatewayLink) {
        link.deadline?.cancel()
        guard let frame = try? decoder.decode(ResponseFrame<HelloOk>.self, from: data) else {
            close(link, code: GatewayCloseCode.policyViolation, reason: "invalid connect response")
            connectionLost()
            return
        }
        if frame.isOk, let hello = frame.payload {
            opened(hello, link: link)
        } else if let error = frame.error {
            refused(error, link: link)
        } else {
            close(link, code: GatewayCloseCode.policyViolation, reason: "invalid connect response")
            connectionLost()
        }
    }

    private func opened(_ hello: HelloOk, link: GatewayLink) {
        link.phase = .open(hello)
        if let token = hello.auth.deviceToken {
            let issued = DeviceToken(token: token, role: hello.auth.role, scopes: hello.auth.scopes)
            if issued != deviceToken {
                deviceToken = issued
                writeStore { try await $0.saveDeviceToken(issued) }
            }
        }
        gatewayToken = nil
        approvalPolling = false
        approvalRequestId = nil
        backoff.reset()
        setState(.connected(Connection(
            serverVersion: hello.server.version,
            authMethod: hello.auth.method,
            role: hello.auth.role,
            scopes: hello.auth.scopes,
            policy: hello.policy
        )))
        startWatchdog(link, tickIntervalMs: hello.policy.tickIntervalMs)
        _ = reducer.reduce(.reset)
        baselineRequested = false
        // Subscribe first; history is read once the gateway has answered (receivedSubscription),
        // so no message falls between the two.
        subscribe(link)
    }

    /// The connect's error decides what happens next (docs/fork/PLAN.md section 6).
    private func refused(_ error: GatewayErrorShape, link: GatewayLink) {
        close(link, code: GatewayCloseCode.normal, reason: "connect refused")
        switch ConnectFailureAction(error: error) {
        case let .retry(retryAfterMs):
            connectionLost(retryAfterMs: retryAfterMs)
        case let .waitForApproval(requestId, _):
            let replaced = approvalRequestId != nil && requestId != nil && requestId != approvalRequestId
            approvalRequestId = requestId ?? approvalRequestId
            if replaced {
                approvalPolling = false
            }
            setState(.waitingForApproval(requestId: requestId, replaced: replaced))
            if approvalPolling {
                scheduleConnect(after: Self.approvalPollInterval)
            }
        case .pairAgain:
            isRunning = false
            gatewayToken = nil
            deviceToken = nil
            approvalPolling = false
            approvalRequestId = nil
            writeStore { try await $0.deleteDeviceToken() }
            setState(.pairAgain)
        case let .stop(reason):
            isRunning = false
            gatewayToken = nil
            approvalPolling = false
            setState(.stopped(reason))
        }
    }
}

// MARK: - Staying connected

extension GatewayClient {
    /// Closes the socket with 4000 after twice the tick interval without any frame; checks once
    /// per interval, as the reference client does.
    private func startWatchdog(_ link: GatewayLink, tickIntervalMs: Int) {
        let interval = Duration.milliseconds(tickIntervalMs > 0 ? tickIntervalMs : 30_000)
        let clock = clock
        let id = link.id
        link.watchdog = Task { [weak self] in
            while true {
                do {
                    try await clock.sleep(interval)
                } catch {
                    return
                }
                guard let self, await self.linkIsAlive(linkId: id, tickInterval: interval) else { return }
            }
        }
    }

    private func linkIsAlive(linkId: Int, tickInterval: Duration) -> Bool {
        guard let link, link.id == linkId else { return false }
        guard clock.elapsed() - link.lastActivity >= tickInterval * 2 else { return true }
        close(link, code: GatewayCloseCode.reconnect, reason: "tick timeout")
        connectionLost()
        return false
    }

    private func socketClosed(_ closed: GatewaySocketClosed, linkId: Int) {
        guard let link, link.id == linkId else { return }
        tearDown(link)
        eventSink.yield(.closed(code: closed.code, reason: closed.reason))
        connectionLost()
    }

    private func sendFailed(linkId: Int) {
        guard let link, link.id == linkId else { return }
        close(link, code: GatewayCloseCode.reconnect, reason: "send failed")
        connectionLost()
    }

    /// The link is gone without a refusal: poll again while waiting for approval, else reconnect
    /// with backoff. A close code never stops the client by itself; the next connect's error does.
    private func connectionLost(retryAfterMs: Int? = nil) {
        guard isRunning else { return }
        if case .waitingForApproval = state {
            if approvalPolling {
                scheduleConnect(after: Self.approvalPollInterval)
            }
            return
        }
        let delayMs = backoff.nextDelayMs(retryAfterMs: retryAfterMs, using: &random)
        setState(.reconnecting(delayMs: delayMs))
        scheduleConnect(after: .milliseconds(delayMs))
    }

    /// Closes the socket and forgets the link: its timers stop and its requests fail with
    /// `connectionLost`.
    private func close(_ link: GatewayLink, code: Int, reason: String) {
        tearDown(link)
        eventSink.yield(.closed(code: code, reason: reason))
        let socket = link.socket
        Task {
            await socket.close(code: code, reason: reason)
        }
    }

    private func tearDown(_ link: GatewayLink) {
        if self.link === link {
            self.link = nil
        }
        link.reader?.cancel()
        link.writer?.cancel()
        link.deadline?.cancel()
        link.watchdog?.cancel()
        for task in link.tasks {
            task.cancel()
        }
        link.outbox.finish()
        baselineRequested = false
        for (id, request) in pending where request.linkId == link.id {
            pending[id] = nil
            request.timeout.cancel()
            if case let .caller(continuation) = request.waiter {
                continuation.resume(throwing: GatewayClientError.connectionLost)
            }
        }
    }

    private func setState(_ newState: State) {
        guard newState != state else { return }
        state = newState
        eventSink.yield(.state(newState))
    }

    private func writeStore(_ write: @escaping @Sendable (any DeviceTokenStore) async throws -> Void) {
        let previous = storeWrites
        let store = tokenStore
        storeWrites = Task {
            await previous?.value
            try? await write(store)
        }
    }
}

// MARK: - Chat

extension GatewayClient {
    private func chatEvent(_ data: Data) -> ChatEvent? {
        try? decoder.decode(EventFrame<ChatEvent>.self, from: data).payload
    }

    private func apply(_ event: ChatEvent) {
        let streamed = reducer.streamedText(of: event.runId) ?? ""
        guard let output = reducer.reduce(.event(event)) else { return }
        guard case let .ended(runId, outcome, text) = output else {
            handle(output)
            return
        }
        let message = event.kind.endMessage
        let fallback: ChatReplyShape.Fallback? = if !(message?.text ?? "").isEmpty || text.isEmpty {
            nil
        } else if text == streamed {
            .streamedText
        } else {
            .content(streamedLength: streamed.count)
        }
        let shape = ChatReplyShape(source: .event(message?.shape), fallback: fallback)
        ended(runId, outcome: outcome, text: text, shape: shape)
    }

    private func handle(_ output: ChatStreamReducer.Output) {
        switch output {
        case let .text(runId, fullText):
            follow(runId)
            // A run the reducer superseded ends silently.
            followedRuns.removeAll { reducer.hasEnded($0) }
            eventSink.yield(.reply(.text(runId: runId, fullText: fullText)))
        case let .ended(runId, outcome, text):
            ended(runId, outcome: outcome, text: text, shape: nil)
        case let .needsBaseline(runId):
            follow(runId)
            if !baselineRequested, let link, link.isOpen {
                baselineRequested = true
                requestHistory(.baseline(runId: runId), link: link)
            }
        }
    }

    /// The live stream ended a run. A final with no text may mean the reply went another way, such
    /// as the message tool, so look for the run's messages (docs/fork/DECISIONS.md 93).
    private func ended(_ runId: String, outcome: ChatStreamReducer.Outcome, text: String, shape: ChatReplyShape?) {
        followedRuns.removeAll { $0 == runId }
        eventSink.yield(.reply(.ended(runId: runId, outcome: outcome, text: text, shape: shape)))
        if outcome == .final, text.isEmpty {
            scheduleReplyLook(runId)
        }
    }

    func follow(_ runId: String) {
        if !followedRuns.contains(runId) {
            followedRuns.append(runId)
        }
    }

    private func acknowledged(_ ack: ChatSendAck) {
        guard !reducer.hasEnded(ack.runId) else { return }
        follow(ack.runId)
        // `ok` answers a retried send whose turn the gateway already took: its run may have
        // ended unseen, so look for its reply.
        if ack.status == "ok", reducer.currentRunId != ack.runId, let link, link.isOpen {
            requestHistory(.recover(runId: ack.runId, lastTry: false), link: link)
        }
    }

    func requestHistory(_ purpose: GatewayHistoryPurpose, link: GatewayLink) {
        let id = nextRequestId(GatewayMethod.chatHistory)
        let params = ChatHistoryParams(sessionKey: configuration.sessionKey, limit: configuration.historyLimit)
        guard let text = encode(RequestFrame(id: id, method: GatewayMethod.chatHistory, params: params)) else {
            return
        }
        pending[id] = GatewayPendingRequest(
            linkId: link.id,
            waiter: .history(purpose),
            timeout: startTimeout(requestId: id)
        )
        link.outbox.yield(text)
    }

    /// Subscribes to the session's messages on a new socket, with a fixed subscription id and no
    /// `mode`: `narration` would send digests instead of whole messages.
    private func subscribe(_ link: GatewayLink) {
        let id = nextRequestId(GatewayMethod.sessionsMessagesSubscribe)
        let params = SessionsMessagesSubscribeParams(
            key: configuration.sessionKey,
            subscriptionId: Self.sessionSubscriptionId
        )
        guard let text = encode(RequestFrame(id: id, method: GatewayMethod.sessionsMessagesSubscribe, params: params))
        else { return }
        let timeout = startTimeout(requestId: id)
        pending[id] = GatewayPendingRequest(linkId: link.id, waiter: .subscription, timeout: timeout)
        link.outbox.yield(text)
    }

    /// The subscription is in place, or the gateway refused it: either way, read history now.
    /// A refusal is reported, and Chat still gets each run's reply; only messages sent outside a
    /// reply, such as the message tool's, then wait for the next reconnect's reconcile.
    private func receivedSubscription(_ data: Data, link: GatewayLink) {
        let frame = try? decoder.decode(ResponseFrame<GatewayIgnoredPayload>.self, from: data)
        if frame?.isOk != true {
            eventSink.yield(.subscriptionFailed(code: frame?.error?.code ?? "invalid response"))
        }
        if link.isOpen {
            requestHistory(.connected, link: link)
        }
    }

    private func receivedHistory(_ data: Data, purpose: GatewayHistoryPurpose) {
        if case .baseline = purpose {
            baselineRequested = false
        }
        guard let frame = try? decoder.decode(ResponseFrame<ChatHistoryPage>.self, from: data),
              frame.isOk, let page = frame.payload
        else { return }
        switch purpose {
        case .connected:
            // Runs followed before the drop that aren't in flight ended meanwhile. Resolve them
            // before adopting the run in flight, so their endings come first; then report the
            // messages that arrived while the socket was down.
            let inFlightId = page.inFlightRun?.runId
            let endedRuns = followedRuns.filter { $0 != inFlightId }
            for runId in endedRuns {
                resolve(runId, page: page, lastTry: false)
            }
            if let run = page.inFlightRun {
                adopt(run)
            }
            reconcile(page, skipping: Set(endedRuns))
        case let .baseline(runId):
            if let run = page.inFlightRun, run.runId == runId {
                adopt(run)
            }
        case let .recover(runId, lastTry):
            if let run = page.inFlightRun, run.runId == runId {
                adopt(run)
            } else {
                resolve(runId, page: page, lastTry: lastTry)
            }
        case .reconcile:
            reconcile(page, skipping: Set(followedRuns))
        case let .unanswered(runId):
            lookedForReply(runId, page: page)
        }
    }

    private func adopt(_ run: ChatInFlightRun) {
        if let output = reducer.reduce(.adopt(run)) {
            handle(output)
        }
    }
}
