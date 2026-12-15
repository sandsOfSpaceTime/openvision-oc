// OpenVision OC - GatewayEnvironment.swift
// What GatewayService needs from the phone: where the gateway is, whether the app is on screen and
// whether there's a network (docs/fork/PLAN.md sections 6 and 11). The simulator tests replace each
// part, so nothing in them sleeps or touches a real gateway.

import Foundation
import Network
import OVCore
import UIKit

/// The two settings the gateway connection reads.
@MainActor
protocol GatewaySettings: AnyObject {
    /// As typed or saved. May be empty or invalid.
    var gatewayAddress: String { get set }
    var gatewaySessionKey: String { get }
    /// Deletes what upstream's client saved and the fork never uses.
    func removeUpstreamGatewaySecrets()
}

/// Reports when the phone loses its network and gets it back.
@MainActor
protocol NetworkWatching: AnyObject {
    /// Called with true when there's a network. The first call says how things stand.
    func start(_ onChange: @escaping @MainActor (Bool) -> Void)
}

@MainActor
struct GatewayEnvironment {
    var settings: any GatewaySettings
    var keys: DeviceKeyStore
    var transport: any GatewayTransport
    var clock: any Clock<Duration>
    var network: any NetworkWatching
    /// Posts UIKit's background and foreground notifications.
    var notifications: NotificationCenter
    var isInBackground: () -> Bool
    var appVersion: String

    static func live() -> GatewayEnvironment {
        GatewayEnvironment(
            settings: SettingsManager.shared,
            keys: .shared,
            // Keeps nothing on disk: no cache, cookies or credentials.
            transport: URLSessionGatewayTransport(configuration: .ephemeral),
            clock: ContinuousClock(),
            network: PathNetwork(),
            notifications: .default,
            isInBackground: { UIApplication.shared.applicationState == .background },
            appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        )
    }
}

/// NWPathMonitor, on the main actor.
@MainActor
final class PathNetwork: NetworkWatching {
    private let monitor = NWPathMonitor()

    func start(_ onChange: @escaping @MainActor (Bool) -> Void) {
        monitor.pathUpdateHandler = { path in
            let isAvailable = path.status == .satisfied
            Task { @MainActor in
                onChange(isAvailable)
            }
        }
        monitor.start(queue: DispatchQueue(label: "openvision.oc.network"))
    }

    deinit {
        monitor.cancel()
    }
}

extension SettingsManager: GatewaySettings {
    var gatewayAddress: String {
        get { settings.openClawGatewayURL }
        set {
            settings.openClawGatewayURL = newValue
            saveNow()
        }
    }

    var gatewaySessionKey: String {
        ChatSessionKey.normalized(settings.openClawSessionKey) ?? GatewayClient.defaultSessionKey
    }

    func removeUpstreamGatewaySecrets() {
        var cleaned = settings
        // The shared token is only ever typed in to pair.
        cleaned.openClawAuthToken = ""
        // Upstream's client took an address with the token in it.
        do {
            _ = try ServeURL(cleaned.openClawGatewayURL)
        } catch ServeURLProblem.hasCredentials, ServeURLProblem.hasQuery {
            cleaned.openClawGatewayURL = ""
        } catch {
            // Empty or mistyped: nothing secret in it.
        }
        guard cleaned != settings else { return }
        OCLog.info(.gateway, "Deleted the gateway token an earlier build had saved")
        settings = cleaned
        saveNow()
    }
}
