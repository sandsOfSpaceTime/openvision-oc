// OpenVision - OpenClawService.swift
// The voice agent's way to OpenClaw.
//
// OpenVision OC replaced the internals (docs/fork/PLAN.md section 11; decision 84). The connection
// itself, protocol v4 with this phone's own device token, is OpenVision/OC/Gateway/GatewayService.swift
// on top of OVCore's GatewayClient. This class keeps what the rest of the app uses: AIBackend, the
// connection state, and the callbacks the voice screen sets.

import Combine
import Foundation
import ImageIO
import OVCore

/// Sends voice requests to the OpenClaw gateway and hands back the replies.
@MainActor
final class OpenClawService: ObservableObject {
    // MARK: - Singleton

    static let shared = OpenClawService(gateway: .shared)

    // MARK: - Published State

    /// Current connection state
    @Published private(set) var connectionState: AIConnectionState = .disconnected

    /// Whether agent is currently processing a request
    @Published private(set) var isProcessing: Bool = false

    /// Last error message
    @Published private(set) var lastError: String?

    // MARK: - Callbacks

    /// Called when agent sends a text response
    var onAgentMessage: ((String) -> Void)?

    /// Called when agent processing state changes
    var onProcessingChanged: ((Bool) -> Void)?

    /// Tool status and device-side tool calls. Nothing calls these now: the fork connects as an
    /// operator with read and write scopes only, and the gateway sends device tools to nodes
    /// (decision 86). They stay for the voice screen, which sets them.
    var onToolStatusChanged: ((String?, Bool) -> Void)?
    var onToolCall: ((String, [String: Any], @escaping (String) -> Void) -> Void)?

    // MARK: - Internals

    /// How long a voice session waits for the connection when it starts.
    private static let connectWait = Duration.seconds(15)

    private let gateway: GatewayService
    private var subscriptions: Set<AnyCancellable> = []
    /// The voice request being answered.
    private var currentRunId: String?

    init(gateway: GatewayService) {
        self.gateway = gateway
        gateway.$connectionState
            .sink { [weak self] state in
                self?.connectionState = state
            }
            .store(in: &subscriptions)
        gateway.replies
            .sink { [weak self] reply in
                self?.receive(reply)
            }
            .store(in: &subscriptions)
        gateway.start()
    }

    // MARK: - Connection

    /// Waits until the gateway is connected. GatewayService already connects whenever the app is open
    /// and this phone is paired.
    func connect() async throws {
        guard gateway.isPaired else {
            throw AIBackendError.notConfigured
        }
        lastError = nil
        gateway.startAgainIfStopped()
        guard await gateway.waitUntilConnected(within: Self.connectWait) else {
            if case .failed(let reason) = connectionState {
                throw AIBackendError.requestFailed(reason)
            }
            throw AIBackendError.connectionTimeout
        }
    }

    /// The voice session ended. The connection stays, for the Chat tab and the next session; a reply
    /// still on its way is no longer spoken.
    func disconnect() async {
        finish()
    }

    // MARK: - Messages

    /// Send a text message to the AI agent. The reply comes through `onAgentMessage`.
    func sendMessage(_ text: String, imageData: Data? = nil) async throws {
        guard connectionState.isUsable else {
            throw AIBackendError.notConnected
        }
        let turn = ChatTurn(
            sessionKey: gateway.sessionKey,
            message: text,
            attachments: try imageData.map { [try Self.attachment($0)] },
            // A request during a reply steers the agent instead of queueing behind it.
            queueMode: currentRunId == nil ? nil : .interrupt
        )
        let runId = turn.params.idempotencyKey
        currentRunId = runId
        setProcessing(true)
        do {
            if case .stopped = try await gateway.send(turn, from: .voice), currentRunId == runId {
                finish()
            }
        } catch {
            lastError = error.localizedDescription
            if currentRunId == runId {
                finish()
            }
            throw error
        }
    }

    /// Interrupt the AI (barge-in support)
    func interrupt() async {
        guard let runId = currentRunId else { return }
        finish()
        await gateway.abort(runId: runId)
    }

    private func receive(_ reply: GatewayReply) {
        guard reply.origin == .voice, reply.runId == currentRunId,
              case .ended(_, let outcome, let text, _) = reply.reply
        else { return }
        finish()
        switch outcome {
        case .final:
            if !text.isEmpty, !StopCommand.isAbortNotice(text) {
                onAgentMessage?(text)
            }
        case .aborted:
            break
        case .error(let message):
            lastError = message
            onAgentMessage?("Sorry, there was an error: \(String((message ?? "no details").prefix(160)))")
        }
    }

    private func finish() {
        currentRunId = nil
        setProcessing(false)
    }

    private func setProcessing(_ value: Bool) {
        guard isProcessing != value else { return }
        isProcessing = value
        onProcessingChanged?(value)
    }

    /// A photo with its size, which the gateway wants.
    private static func attachment(_ jpeg: Data) throws -> ChatAttachment {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int
        else {
            OCLog.error(.gateway, "A photo of \(jpeg.count) bytes couldn't be read")
            throw AIBackendError.requestFailed("The photo couldn't be read.")
        }
        return .jpeg(jpeg, width: width, height: height)
    }
}
