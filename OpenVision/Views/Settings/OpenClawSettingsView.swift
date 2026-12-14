// OpenVision - OpenClawSettingsView.swift
// OpenClaw gateway settings

import SwiftUI

/// OpenVision OC: the fork's own screen, because the phone pairs with the gateway instead of saving
/// its shared token (OpenVision/OC/Gateway/GatewaySettingsView.swift).
struct OpenClawSettingsView: View {
    var body: some View {
        GatewaySettingsView()
    }
}

#Preview {
    NavigationStack {
        OpenClawSettingsView()
            .environmentObject(SettingsManager.shared)
    }
}
