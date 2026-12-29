// OpenVision OC - GatewayService.swift
// The app's connection to its OpenClaw gateway (docs/fork/PLAN.md sections 6, 7 and 11). It runs
// OVCore's GatewayClient and decides when to: whenever the app is open and paired, and in the
// background only while a voice session is active (decision 84). It starts the client again when the
// app or the network comes back, sends turns, and passes replies on with who asked for them.
// PairingFlow drives pairing, GatewayChat is the typed chat, and OpenClawService is upstream's voice
// screen's way in.
//
// The address, device id, session key, request ids, close reasons and the gateway's own error text
// are logged as private, and tokens and keys never (docs/fork/PLAN.md section 10).

import Combine
import Foundation
import OVCore
import UIKit

@MainActor
final class GatewayService: ObservableObject {
    static let shared = GatewayService(.live())

    /// How long a turn waits for a connection before it fails.
    nonisolated static let connectionWait = Duration.seconds(60)
    /// How many times one turn is sent again after a lost connection or no answer.
    nonisolated static let resendLimit = 3

    // MARK: State

    /// OVCore's state for the current client.
    @Published private(set) var state: GatewayClient.State = .idle
    /// The same for the rest of the app, which knows upstream's states.
    @Published private(set) var connectionState: AIConnectionState = .disconnected
    /// True from `pair` until it ends, one way or the other.
    @Published private(set) var isPairing = false
    /// The last close that wasn't this app's own doing, so a screen can say why it can't connect.
    @Published private(set) var lastClose: GatewaySocketClosed?

    /// Goes up when the saved device key or token may have changed, so Settings reads them again.
    @Published private(set) var secretsVersion = 0

    /// Every reply in the session, in order.
    let replies = PassthroughSubject<GatewayReply, Never>()

    /// Keeps the connection open in the background. Pocket mode sets it (phase 3); until then it
    /// stays false, so leaving the app closes the connection, as upstream does.
    var isVoiceSessionActive = false {
        didSet {
            guard isStarted, isVoiceSessionActive != oldValue else { return }
            update()
        }
    }

    let environment: GatewayEnvironment

    private struct Target: Equatable {
        let gateway: ServeURL
        let sessionKey: String
    }

    private var client: GatewayClient?
    private var target: Target?
    private var eventTask: Task<Void, Never>?
    /// Calls on the client run one after another: without this, "stop" and then "start" from two
    /// tasks could arrive the other way round.
    private var commands: Task<Void, Never>?
    /// Whether the last command left the client running.
    private var isRunning = false
    private var isStarted = false
    private var isInBackground = false
    private var hasNetwork = true
    private var observers: Set<AnyCancellable> = []

    private let connections: ConnectionWaiters
    private var attempt = 0
    /// Set when a connection was lost, so that the next one counts as a reconnect.
    private var lostConnection = false
    private var startProblem: String?
    private var origins = RunOrigins()

    init(_ environment: GatewayEnvironment) {
        self.environment = environment
        connections = ConnectionWaiters(clock: environment.clock)
    }

    // MARK: - Lifecycle

    /// Starts following the app, the network and the settings, and connects when paired. The first
    /// screen that needs the gateway calls it; later calls do nothing.
    func start() {
        guard !isStarted else { return }
        isStarted = true
        isInBackground = environment.isInBackground()
        environment.settings.removeUpstreamGatewaySecrets()
        observe(UIApplication.didEnterBackgroundNotification) { $0.appMoved(toBackground: true) }
        observe(UIApplication.willEnterForegroundNotification) { $0.appMoved(toBackground: false) }
        // After a launch before the first unlock, when the Keychain couldn't be read.
        observe(UIApplication.protectedDataDidBecomeAvailableNotification) {
            $0.environment.settings.removeUpstreamGatewaySecrets()
            $0.update()
        }
        environment.network.start { [weak self] isAvailable in
            self?.networkChanged(isAvailable)
        }
        update()
    }

    /// Call after a change of the Serve URL, the session key or the saved secrets.
    func settingsChanged() {
        guard isStarted else { return }
        update()
    }

    /// The gateway in Settings, if its address is valid.
    var gateway: ServeURL? {
        try? ServeURL(environment.settings.gatewayAddress)
    }

    var isPaired: Bool {
        gateway.map { environment.keys.isPaired(with: $0) } ?? false
    }

    private var mayConnect: Bool {
        !isInBackground || isVoiceSessionActive
    }

    private func observe(_ name: Notification.Name, _ action: @escaping @MainActor (GatewayService) -> Void) {
        // UIKit posts these on the main thread.
        environment.notifications.publisher(for: name)
            .sink { [weak self] _ in
                if let self { action(self) }
            }
            .store(in: &observers)
    }

    /// Brings the client in line with the settings and the app: running, stopped or replaced.
    private func update() {
        guard !isPairing else { return }
        let wanted = gateway.map { Target(gateway: $0, sessionKey: environment.settings.gatewaySessionKey) }
        if wanted != target {
            dropClient()
            target = wanted
        }
        // Just after pairing, the token may still be on its way to the Keychain.
        let isPaired = wanted.map { environment.keys.isPaired(with: $0.gateway) } ?? false
        if mayConnect, isPaired || (isRunning && isConnected) {
            startClient()
        } else {
            stopClient()
            if !isPaired {
                connections.failAll()
            }
        }
        refreshConnectionState()
    }
    private func appMoved(toBackground: Bool) {
        guard isInBackground != toBackground else { return }
        isInBackground = toBackground
        guard isPairing else {
            if toBackground, !mayConnect {
                OCLog.info(.gateway, "In the background: closing the connection")
            }
            update()
            return
        }
        // stop() would wipe the shared token while you approve the request on the VPS, so only the
        // retries pause. A request replaced meanwhile still waits for you to accept the new one.
        if toBackground {
            run { await $0.setApprovalPolling(false) }
        } else if !isNewRequestWaiting {
            run {
                await $0.setApprovalPolling(true)
                await $0.networkReturned()
            }
        }
    }

    private func networkChanged(_ isAvailable: Bool) {
        guard hasNetwork != isAvailable else { return }
        hasNetwork = isAvailable
        OCLog.info(.gateway, isAvailable ? "The network is back" : "The network is gone")
        if isAvailable, isRunning, mayConnect {
            // The old socket can look open for a minute, so replace it now. Only after a real loss:
            // Tailscale keeps sockets alive from Wi-Fi to cellular.
            run { await $0.networkReturned() }
        }
        refreshConnectionState()
    }

    // MARK: - The client

    /// Runs `command` on the current client, after every command before it.
    private func run(_ command: @escaping @Sendable (GatewayClient) async -> Void) {
        guard let client else { return }
        let previous = commands
        commands = Task {
            await previous?.value
            await command(client)
        }
    }

    private func startClient() {
        guard !isRunning, let client = client ?? makeClient() else { return }
        isRunning = true
        startProblem = nil
        attempt = 0
        OCLog.info(.gateway, "Connecting to \(target?.gateway.canonical ?? "", privacy: .private)")
        let previous = commands
        commands = Task { [weak self] in
            await previous?.value
            do {
                try await client.start()
            } catch {
                self?.startFailed(error, client: client)
            }
        }
    }

    private func startFailed(_ error: any Error, client: GatewayClient) {
        guard client === self.client else { return }
        OCLog.error(.gateway, "Couldn't read the device token: \(error: error)")
        isRunning = false
        startProblem = error.localizedDescription
        connections.failAll()
        refreshConnectionState()
    }

    private func stopClient() {
        guard isRunning else { return }
        isRunning = false
        lostConnection = false
        run { await $0.stop() }
    }

    /// Stops the client and forgets it, its state and its events.
    private func dropClient() {
        stopClient()
        eventTask?.cancel()
        eventTask = nil
        client = nil
        target = nil
        state = .idle
        lastClose = nil
        startProblem = nil
    }

    /// A client for `target`. Makes this phone's device key if there's none yet.
    private func makeClient() -> GatewayClient? {
        guard let target else { return nil }
        let identity: DeviceIdentity
        do {
            identity = try environment.keys.identity()
        } catch {
            OCLog.error(.gateway, "No device key: \(error: error)")
            startProblem = error.localizedDescription
            return nil
        }
        let client = GatewayClient(
            configuration: GatewayClient.Configuration(
                url: target.gateway.url,
                sessionKey: target.sessionKey,
                appVersion: environment.appVersion
            ),
            identity: identity,
            tokenStore: environment.keys.tokens(for: target.gateway),
            transport: environment.transport,
            clock: environment.clock
        )
        self.client = client
        // Not the client itself: it ends its events when it goes, and this task with them.
        let events = client.events
        eventTask = Task { [weak self] in
            for await event in events {
                guard !Task.isCancelled, let self else { return }
                self.handle(event)
            }
        }
        return client
    }

    // MARK: - Events

    private func handle(_ event: GatewayClient.Event) {
        switch event {
        case .state(let newState):
            stateChanged(to: newState)
        case .reply(let reply):
            let reply = GatewayReply(origin: reply.runId.flatMap { origins[$0] }, reply: reply)
            Self.log(reply.reply)
            replies.send(reply)
        case .subscriptionFailed(let code):
            // A gateway error code or "timeout": a fixed identifier, never the gateway's text.
            OCLog.error(.gateway, "Subscribing to the session's messages failed: \(code, privacy: .public)")
        case .closed(let code, let reason):
            let closed = GatewaySocketClosed(code: code, reason: reason)
            if let status = closed.refusedStatus {
                OCLog.info(.gateway, "Refused with HTTP \(status)")
            } else {
                OCLog.info(.gateway, "Closed with \(code) (\(reason, privacy: .private))")
            }
            OCLog.count(closeCode: code)
            if code != GatewayCloseCode.normal {
                lastClose = closed
                if case .connected = state {
                    lostConnection = true
                }
            }
        }
    }

    /// How each reply ended and each session message came, as shapes and lengths: never the text
    /// (docs/fork/DECISIONS.md 95).
    private static func log(_ reply: GatewayClient.Reply) {
        switch reply {
        case .text:
            break
        case .ended(_, let outcome, let text, let shape):
            let found = shape?.description ?? "no shape"
            let name = outcome.logName
            let length = text.count
            OCLog.info(
                .gateway,
                "Reply ended: \(name, privacy: .public), \(length) characters, \(found, privacy: .public)"
            )
        case .sessionMessage(let message):
            let how = message.wasFetchedWhole ? "fetched whole" : message.isIncomplete ? "incomplete" : "as sent"
            let shape = message.shape?.description ?? "no shape"
            let length = message.text.count
            OCLog.info(
                .gateway,
                "Session message: \(length) characters, \(how, privacy: .public), \(shape, privacy: .public)"
            )
        case .unanswered:
            OCLog.info(.gateway, "A run ended without a reply")
        }
    }

    private func stateChanged(to newState: GatewayClient.State) {
        state = newState
        switch newState {
        case .idle, .connecting:
            break
        case .connected(let connection):
            connected(connection)
        case .reconnecting(let delayMs):
            attempt += 1
            OCLog.info(.gateway, "Attempt \(attempt) in \(delayMs) ms")
        case .waitingForApproval(let requestId, let replaced):
            let step = replaced ? "A new pairing request is waiting" : "Waiting for approval of the pairing request"
            OCLog.info(.gateway, "\(step, privacy: .public): \(requestId ?? "no id", privacy: .private)")
            OCLog.count(replaced ? .pairingReplaced : .pairingWaiting)
        case .pairAgain:
            OCLog.error(.gateway, "No device token the gateway accepts: pair again")
            stoppedByItself()
            secretsChangedInClient()
        case .stopped(let reason):
            OCLog.error(.gateway, "The gateway refused: \(reason.rawValue, privacy: .public)")
            stoppedByItself()
        }
        refreshConnectionState()
    }

    private func connected(_ connection: GatewayClient.Connection) {
        let method = connection.authMethod ?? "unknown"
        let scopes = connection.scopes.joined(separator: ",")
        OCLog.info(.gateway, """
        Connected to OpenClaw \(connection.serverVersion, privacy: .public) with \(method, privacy: .public), \
        scopes \(scopes, privacy: .public)
        """)
        OCLog.count(.gatewayConnects)
        if lostConnection {
            OCLog.count(.gatewayReconnects)
        }
        lostConnection = false
        attempt = 0
        lastClose = nil
        if isPairing {
            isPairing = false
            OCLog.info(.gateway, "Paired")
            OCLog.count(.pairingDone)
            // Only now: a mistyped address must not replace one that works.
            if let target {
                environment.settings.gatewayAddress = target.gateway.canonical
            }
        }
        secretsChangedInClient()
        connections.connected()
        // The app may have gone to the background while the last step was on its way.
        if !mayConnect {
            update()
        }
    }

    /// The client saves or deletes the device token after its state changes: say so once it has.
    private func secretsChangedInClient() {
        guard let client else { return }
        Task { [weak self] in
            await client.storeWritesFinished()
            self?.secretsChanged()
        }
    }

    private func secretsChanged() {
        secretsVersion += 1
        refreshConnectionState()
    }

    /// The client stopped by itself, and needs you.
    private func stoppedByItself() {
        isRunning = false
        lostConnection = false
        if isPairing {
            isPairing = false
            OCLog.count(.pairingFailed)
        }
        connections.failAll()
    }

    private func refreshConnectionState() {
        let newState = AIConnectionState(
            state,
            isPaused: !mayConnect || !hasNetwork,
            attempt: attempt,
            startProblem: startProblem,
            isPaired: isPaired
        )
        if newState != connectionState {
            connectionState = newState
        }
    }
}

// MARK: - Pairing

extension GatewayService {
    private var isNewRequestWaiting: Bool {
        if case .waitingForApproval(_, true) = state { return true }
        return false
    }

    /// Pairs with `gateway` using its shared token, which goes to the client and nowhere else: it is
    /// in memory until hello-ok or any stop, and never logged.
    func pair(with gateway: ServeURL, gatewayToken: String) {
        start()
        isPairing = true
        // A new client, so nothing from before shows as this pairing's progress.
        dropClient()
        target = Target(gateway: gateway, sessionKey: environment.settings.gatewaySessionKey)
        OCLog.info(.gateway, "Pairing with \(gateway.canonical, privacy: .private)")
        OCLog.count(.pairingStarted)
        guard makeClient() != nil else {
            stoppedByItself()
            refreshConnectionState()
            return
        }
        isRunning = true
        attempt = 0
        run {
            await $0.pair(gatewayToken: gatewayToken)
            await $0.setApprovalPolling(true)
        }
        refreshConnectionState()
    }

    /// You saw that the first request expired or was rejected: wait for the new one.
    func waitForNewRequest() {
        guard isPairing else { return }
        run { await $0.setApprovalPolling(true) }
    }

    /// Call when the pairing screen closes. Stops a pairing that isn't finished, which wipes the
    /// shared token, and connects again if this phone is still paired with the saved address.
    func pairingScreenClosed() {
        if isPairing {
            OCLog.info(.gateway, "Pairing cancelled")
            isPairing = false
            dropClient()
        }
        update()
    }

    /// Disconnects and drops everything that came from the gateway. ForgetEverything then deletes the
    /// secrets and settings.
    func forget() async {
        isPairing = false
        dropClient()
        await settled()
        environment.keys.deleteKey()
        origins = RunOrigins()
        connections.failAll()
        secretsChanged()
    }

    /// Deletes the device token, or the device key and the token with it, and disconnects. The
    /// gateway still lists the device until you remove it there.
    func deleteSecret(key: Bool) {
        OCLog.info(.gateway, key ? "Deleting the device key and token" : "Deleting the device token")
        dropClient()
        if key {
            environment.keys.deleteKey()
        } else {
            environment.keys.deleteToken()
        }
        update()
        secretsChanged()
    }

    /// Tries again after the gateway refused, or at once instead of waiting out a delay.
    func retry() {
        if isRunning {
            run { await $0.reconnectNow() }
        } else {
            update()
        }
    }

    /// The same, leaving a client that is already trying alone.
    func startAgainIfStopped() {
        if !isRunning {
            update()
        }
    }

    /// Waits until every command so far has reached the client.
    func settled() async {
        await commands?.value
    }
}

// MARK: - Turns

extension GatewayService {
    var sessionKey: String {
        target?.sessionKey ?? environment.settings.gatewaySessionKey
    }

    /// How big a photo may be, from the last hello-ok.
    var photoLimits: PhotoLimits {
        guard case .connected(let connection) = state else { return .unknown }
        return PhotoLimits(connection.policy)
    }

    /// Sends one turn. When the connection drops before the answer, it sends the same turn once
    /// connected again: its idempotency key makes the gateway run it once (D13).
    func send(_ turn: ChatTurn, from origin: TurnOrigin) async throws(GatewayClientError) -> ChatSendReply {
        origins.remember(turn.params.idempotencyKey, origin)
        var resends = 0
        while true {
            guard let client = await connectedClient() else { throw .notConnected }
            let seen = connections.count
            do {
                let reply = try await client.send(turn)
                if let runId = reply.ack?.runId {
                    origins.remember(runId, origin)
                }
                return reply
            } catch {
                let isDrop = error == .connectionLost || error == .notConnected
                guard isDrop || error == .timedOut, resends < Self.resendLimit else { throw error }
                resends += 1
                OCLog.info(.gateway, "No answer to a turn (\(error.logName, privacy: .public)): sending it again")
                OCLog.count(.turnsResent)
                // The drop's own event may still be on its way here, so wait for another connection,
                // not for the state to say "connected".
                if isDrop {
                    guard await nextConnection(after: seen) else { throw error }
                }
            }
        }
    }

    /// Stops a run, or every run in the session when `runId` is nil.
    @discardableResult
    func abort(runId: String?) async -> Bool {
        guard let client else { return false }
        do {
            return try await client.abort(runId: runId).isOk
        } catch {
            OCLog.error(.gateway, "Couldn't stop the run: \(error.logName, privacy: .public)")
            return false
        }
    }

    /// Waits up to `limit` for a connection, for a voice session that is starting.
    func waitUntilConnected(within limit: Duration = GatewayService.connectionWait) async -> Bool {
        start()
        return await connectedClient(within: limit) != nil
    }

    private var isConnected: Bool {
        if case .connected = state { return true }
        return false
    }

    private func connectedClient(within limit: Duration = GatewayService.connectionWait) async -> GatewayClient? {
        if isConnected, let client {
            return client
        }
        guard await nextConnection(after: connections.count, within: limit) else { return nil }
        return client
    }

    /// False at once when no connection can come because you have to pair first.
    private func nextConnection(after seen: Int, within limit: Duration = GatewayService.connectionWait) async -> Bool {
        // In the background the client is stopped, and starts again when you come back.
        guard isRunning || (!mayConnect && isPaired) else { return false }
        return await connections.wait(after: seen, within: limit)
    }
}
