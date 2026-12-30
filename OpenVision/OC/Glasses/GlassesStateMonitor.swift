// OpenVision OC - GlassesStateMonitor.swift
// The active glasses' battery, worn state, hinges, temperature, link and compatibility, from the
// toolkit's device state listener (1.1 replaced deviceStateStream with Device.addDeviceStateListener;
// docs/fork/PLAN.md section 8). Shown in Diagnostics and logged when something other than the
// battery changes, or the battery crosses a ten. Spoken warnings come with Pocket mode (sessions 3.x).

import Foundation
import MWDATCore

@MainActor
final class GlassesStateMonitor: ObservableObject {
    @Published private(set) var state: DeviceState?

    private var token: (any AnyListenerToken)?
    private var deviceID: DeviceIdentifier?
    private var lastLogged: String?

    /// Starts watching `device`, or stops when it's nil.
    func watch(_ device: Device?) {
        guard device?.identifier != deviceID else { return }
        stop()
        guard let device else { return }
        deviceID = device.identifier
        // The listener reports changes; start from what the device knows now.
        update(DeviceState(
            linkState: device.linkState, compatibility: device.compatibility(),
            batteryLevel: device.batteryLevel, chargingState: device.chargingState,
            donState: device.donState, hingeState: device.hingeState, thermalLevel: device.thermalLevel
        ))
        token = device.addDeviceStateListener { [weak self] state in
            Task { @MainActor in self?.update(state) }
        }
    }

    func stop() {
        if let token {
            Task { await token.cancel() }
        }
        token = nil
        deviceID = nil
        state = nil
        lastLogged = nil
    }

    private func update(_ newState: DeviceState) {
        state = newState
        let line = Self.summary(newState, batteryStep: 10)
        guard line != lastLogged else { return }
        lastLogged = line
        OCLog.info(.glasses, "Glasses state: \(line, privacy: .public)")
    }

    /// "battery 80%, worn, open, thermal none, connected, compatible". With `batteryStep`, the
    /// battery is rounded down to that step, so the log doesn't get a line per percent.
    nonisolated static func summary(_ state: DeviceState, batteryStep: Int = 1) -> String {
        var battery = "battery ?"
        if let level = state.batteryLevel {
            let step = max(batteryStep, 1)
            battery = "battery \(level / step * step)%"
            if state.chargingState == .charging { battery += " charging" }
        }
        let worn: String
        switch state.donState {
        case .donned: worn = "worn"
        case .doffed: worn = "not worn"
        case .unknown: worn = "worn ?"
        }
        let hinges: String
        switch state.hingeState {
        case .open: hinges = "open"
        case .closed: hinges = "folded"
        case .unknown: hinges = "hinges ?"
        }
        let thermal = "thermal \(state.thermalLevel.logName)"
        return [battery, worn, hinges, thermal, state.linkState.logName, state.compatibility.logName]
            .joined(separator: ", ")
    }
}

// Names for the toolkit's states in logs and Diagnostics, spelled out rather than taken from
// String(describing:), which needs reflection metadata a binary framework may not carry.

extension LinkState {
    var logName: String {
        switch self {
        case .disconnected: return "disconnected"
        case .connecting: return "connecting"
        case .connected: return "connected"
        }
    }
}

extension ThermalLevel {
    /// Whether heat is a reason to refuse a photo. Nil when the glasses don't say, or are only warm.
    var isHot: Bool? {
        switch self {
        case .severe, .critical, .emergency, .shutdown: return true
        case .none, .light: return false
        case .unknown, .moderate: return nil
        }
    }

    var logName: String {
        switch self {
        case .unknown: return "unknown"
        case .none: return "none"
        case .light: return "light"
        case .moderate: return "moderate"
        case .severe: return "severe"
        case .critical: return "critical"
        case .emergency: return "emergency"
        case .shutdown: return "shutdown"
        }
    }
}

extension Compatibility {
    var logName: String {
        switch self {
        case .undefined: return "undefined"
        case .compatible: return "compatible"
        case .deviceUpdateRequired: return "deviceUpdateRequired"
        case .sdkUpdateRequired: return "sdkUpdateRequired"
        @unknown default: return "other"
        }
    }
}

extension PermissionStatus {
    var logName: String {
        switch self {
        case .granted: return "granted"
        case .denied: return "denied"
        @unknown default: return "other"
        }
    }
}

extension RegistrationState {
    var logName: String {
        switch self {
        case .unavailable: return "unavailable"
        case .available: return "available"
        case .registering: return "registering"
        case .registered: return "registered"
        }
    }
}
