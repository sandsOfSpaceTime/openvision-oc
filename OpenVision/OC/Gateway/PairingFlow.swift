// OpenVision OC - PairingFlow.swift
// Pairing this phone with the gateway, step by step (docs/fork/PLAN.md section 6, "First pairing"):
// the address and the shared token, connecting, the waiting screen with the request to approve, and
// the end. PairingView draws it. GatewayService does the work; this turns its state into steps.

import Combine
import Foundation
import OVCore

@MainActor
final class PairingFlow: ObservableObject {
    enum Step: Equatable {
        /// Waiting for the address and the token, with what was wrong with the last ones.
        case details(problem: String?)
        /// On the way to the gateway, with why it hasn't worked so far.
        case connecting(trouble: String?)
        /// The gateway holds this request until it's approved there. Tried again every few seconds.
        case waiting(requestId: String?)
        /// The request expired or was rejected and a new one took its place. Nothing is tried until
        /// you choose to wait for the new one.
        case newRequest(requestId: String?)
        case paired
    }

    @Published private(set) var step: Step = .details(problem: nil)

    private let gateway: GatewayService
    private var subscriptions: Set<AnyCancellable> = []
    private var isActive = false

    init(gateway: GatewayService) {
        self.gateway = gateway
    }

    /// The saved address, to start the form with.
    var savedAddress: String {
        gateway.environment.settings.gatewayAddress
    }

    /// Checks what was typed and starts pairing. The caller clears its token field straight after;
    /// nothing here keeps the token.
    func begin(address: String, gatewayToken: String) {
        let url: ServeURL
        do {
            url = try ServeURL(address)
        } catch {
            step = .details(problem: error.message)
            return
        }
        let token = gatewayToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            step = .details(problem: "Enter the gateway's shared token.")
            return
        }
        isActive = true
        step = .connecting(trouble: nil)
        gateway.pair(with: url, gatewayToken: token)
        guard gateway.isPairing else {
            // Couldn't even start: the Keychain is locked or wouldn't save the device key.
            isActive = false
            if case .failed(let reason) = gateway.connectionState {
                step = .details(problem: reason)
            } else {
                step = .details(problem: "Pairing couldn't start.")
            }
            return
        }
        // From here on, so nothing from an earlier connection shows as progress.
        follow()
    }

    func waitForNewRequest() {
        gateway.waitForNewRequest()
    }

    /// Back to the form. Wipes the shared token.
    func startOver() {
        isActive = false
        subscriptions = []
        gateway.pairingScreenClosed()
        step = .details(problem: nil)
    }

    /// Call when the screen goes away.
    func close() {
        isActive = false
        subscriptions = []
        gateway.pairingScreenClosed()
    }

    private func follow() {
        subscriptions = []
        // @Published sends before it stores, so use the values it sends.
        gateway.$state.combineLatest(gateway.$lastClose)
            .sink { [weak self] state, lastClose in
                self?.update(state, lastClose)
            }
            .store(in: &subscriptions)
    }

    private func update(_ state: GatewayClient.State, _ lastClose: GatewaySocketClosed?) {
        guard isActive else { return }
        let next: Step
        switch state {
        case .idle, .connecting, .reconnecting:
            next = .connecting(trouble: lastClose.map(Self.trouble))
        case .waitingForApproval(let requestId, let replaced):
            next = replaced ? .newRequest(requestId: requestId) : .waiting(requestId: requestId)
        case .connected:
            next = .paired
        case .pairAgain:
            next = .details(problem: "The pairing request expired. Start again.")
        case .stopped(let reason):
            next = .details(problem: reason.spokenMessage)
        }
        switch next {
        case .paired, .details:
            isActive = false
        case .connecting, .waiting, .newRequest:
            break
        }
        if step != next {
            step = next
        }
    }

    /// Why a connect failed, as far as its close code tells.
    static func trouble(_ closed: GatewaySocketClosed) -> String {
        let isIngress = closed.code == GatewayCloseCode.policyViolation && closed.reason.contains("ingress")
        if isIngress || closed.refusedStatus == 403 {
            // Decision 49: without it the gateway can't tell who connects through Serve.
            return "The gateway doesn't trust Tailscale Serve's address yet. "
                + "Add it to gateway.trustedProxies on the VPS. Trying again."
        }
        if let status = closed.refusedStatus {
            return "The gateway's address answered with an error (HTTP \(status)). "
                + "Check that OpenClaw is running. Trying again."
        }
        switch closed.code {
        case GatewaySocketClosed.abnormalClosure:
            return "Can't reach the gateway. Check the address, and that Tailscale is connected. Trying again."
        case GatewayCloseCode.reconnect:
            return "The gateway didn't answer. Trying again."
        default:
            return "The gateway closed the connection (\(closed.code)). Trying again."
        }
    }
}

/// What to run on the VPS to approve a request.
enum ApproveCommand {
    static func text(requestId: String?) -> String {
        guard let requestId else {
            return "docker exec \"$OC\" openclaw devices list"
        }
        return "docker exec \"$OC\" openclaw devices approve \(requestId)"
    }
}
