// OpenVision OC - PairingView.swift
// The pairing sheet (docs/fork/PLAN.md section 6, "First pairing"). PairingFlow decides the step;
// this draws it. The shared token is in the text field until Pair is tapped, then only in
// GatewayClient's memory until pairing ends.

import OVCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct PairingView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var flow: PairingFlow
    @State private var address = ""
    @State private var gatewayToken = ""

    init(gateway: GatewayService) {
        _flow = StateObject(wrappedValue: PairingFlow(gateway: gateway))
    }

    var body: some View {
        NavigationStack {
            Form {
                switch flow.step {
                case .details(let problem):
                    details(problem)
                case .connecting(let trouble):
                    connecting(trouble)
                case .waiting(let requestId):
                    waiting(requestId)
                case .newRequest(let requestId):
                    newRequest(requestId)
                case .paired:
                    paired
                }
            }
            .navigationTitle("Pair with OpenClaw")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if flow.step != .paired {
                        Button("Cancel") { dismiss() }
                    }
                }
            }
        }
        // A sheet, and not swiped away by accident: closing it wipes the shared token.
        .interactiveDismissDisabled(flow.step != .paired)
        .onAppear {
            if address.isEmpty {
                address = flow.savedAddress
            }
        }
        .onDisappear {
            gatewayToken = ""
            flow.close()
        }
    }

    // MARK: - Steps

    @ViewBuilder
    private func details(_ problem: String?) -> some View {
        Section {
            TextField("wss://…", text: $address)
                .textContentType(.URL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("pairing.address")
            SecureField("Shared gateway token", text: $gatewayToken)
                // Not a password of this app's: keep iOS from offering to save it.
                .textContentType(.oneTimeCode)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("pairing.token")
        } header: {
            Text("Gateway")
        } footer: {
            Text("The Serve URL starts with wss://. The shared token is used once, to ask for pairing. "
                 + "It stays in memory and is wiped when pairing ends; the phone then uses its own token.")
        }
        if let problem {
            Section {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("pairing.problem")
            }
        }
        Section {
            Button("Pair") {
                let token = gatewayToken
                gatewayToken = ""
                flow.begin(address: address, gatewayToken: token)
            }
            .disabled(address.isEmpty || gatewayToken.isEmpty)
            .accessibilityIdentifier("pairing.pair")
        }
    }

    private func connecting(_ trouble: String?) -> some View {
        Section {
            HStack(spacing: 12) {
                ProgressView()
                Text("Connecting to the gateway…")
            }
            if let trouble {
                Text(trouble)
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder
    private func waiting(_ requestId: String?) -> some View {
        Section {
            HStack(spacing: 12) {
                ProgressView()
                Text("Waiting for you to approve this phone")
            }
            approveCommand(requestId)
        } footer: {
            Text("Run this on the VPS, with OC set to the container's name. The phone checks every few "
                 + "seconds and connects by itself. A request lasts five minutes.")
        }
    }

    @ViewBuilder
    private func newRequest(_ requestId: String?) -> some View {
        Section {
            Label("The first request expired or was rejected. The gateway now has a new one.",
                  systemImage: "arrow.triangle.2.circlepath")
            approveCommand(requestId)
            Button("Wait for the new request") { flow.waitForNewRequest() }
        } footer: {
            Text("If you rejected this phone on the VPS, cancel instead.")
        }
    }

    private var paired: some View {
        Section {
            Label("Paired", systemImage: "checkmark.circle.fill")
                .foregroundStyle(Theme.accent)
                .accessibilityIdentifier("pairing.paired")
            Button("Done") { dismiss() }
        } footer: {
            Text("This phone now has its own device token, which you can revoke on the VPS at any time. "
                 + "The shared token has been wiped.")
        }
    }

    @ViewBuilder
    private func approveCommand(_ requestId: String?) -> some View {
        let command = ApproveCommand.text(requestId: requestId)
        Text(command)
            .font(.footnote.monospaced())
            .textSelection(.enabled)
        Button("Copy", systemImage: "doc.on.doc") {
            // Cleared again after ten minutes: the request is only good for five.
            UIPasteboard.general.setItems(
                [[UTType.utf8PlainText.identifier: command]],
                options: [.expirationDate: Date().addingTimeInterval(600)]
            )
        }
    }
}
