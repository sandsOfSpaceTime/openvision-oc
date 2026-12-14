// OpenVision OC - MetaRegistrationRequestView.swift
// Toolkit 1.1 lets registration start in the Meta AI app: Meta AI opens this app with a request,
// which GlassesManager.handleURL turns into a prompt and this sheet answers. Following the toolkit's
// guidance, "Not now" declines and returns to Meta AI; when connecting fails, the sheet shows why
// and opens Meta AI only if the user picks "Back to Meta AI" (decision 73).

import MWDATCore
import SwiftUI

/// A registration request from Meta AI, waiting for an answer.
struct MetaRegistrationPrompt: Identifiable {
    let id = UUID()
    let request: RegistrationRequest
}

extension View {
    /// Presents registration requests that start in Meta AI. OpenVisionApp applies it once.
    func glassesRegistrationRequest() -> some View {
        modifier(GlassesRegistrationRequestPresenter())
    }
}

private struct GlassesRegistrationRequestPresenter: ViewModifier {
    @ObservedObject private var glasses = GlassesManager.shared

    func body(content: Content) -> some View {
        content.sheet(item: $glasses.registrationPrompt) { prompt in
            MetaRegistrationRequestView(prompt: prompt, glasses: glasses)
        }
    }
}

struct MetaRegistrationRequestView: View {
    let prompt: MetaRegistrationPrompt
    @ObservedObject var glasses: GlassesManager

    @State private var working = false
    @State private var failure: String?

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "eyeglasses")
                .font(.system(size: 48))
                .foregroundStyle(.tint)
            Text("Connect your glasses?")
                .font(.title2.bold())
            Text("Meta AI asks to connect your glasses to OpenVision OC, so it can use their camera when you ask.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)

            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("registrationRequest.failure")
                Button {
                    finish(returnToMetaAI: true)
                } label: {
                    Text("Back to Meta AI").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                Button("Close") { finish(returnToMetaAI: false) }
            } else if working {
                ProgressView("Connecting…")
            } else {
                Button {
                    connect()
                } label: {
                    Text("Connect").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("registrationRequest.connect")
                Button("Not now") { finish(returnToMetaAI: true) }
            }
        }
        .padding(24)
        .disabled(working)
        .interactiveDismissDisabled()
        .presentationDetents([.medium])
    }

    private func connect() {
        working = true
        Task {
            if let problem = await glasses.continueRegistrationRequest(prompt) {
                failure = problem.message
            }
            working = false
        }
    }

    private func finish(returnToMetaAI: Bool) {
        working = true
        Task {
            await glasses.cancelRegistrationRequest(prompt, returnToMetaAI: returnToMetaAI)
            working = false
        }
    }
}
