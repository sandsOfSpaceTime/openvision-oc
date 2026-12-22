// OpenVision OC - DiagnosticsView.swift
// Settings → Diagnostics (docs/fork/PLAN.md section 4): the glasses' registration, devices and
// state, the OpenClaw connection, the audio route, counters since launch and recent events, with
// Export to share all of it as a text file. Everything here is public by construction: states,
// kinds, counts and port types, never transcripts, URLs, ids or names.

import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

struct DiagnosticsView: View {
    @ObservedObject private var glasses = GlassesManager.shared
    @ObservedObject private var monitor = GlassesManager.shared.stateMonitor
    @ObservedObject private var openClaw = OpenClawService.shared
    @ObservedObject private var pocketMode = PocketModeController.shared

    @State private var events: [DiagnosticsLog.Event] = []
    @State private var counters: [DiagnosticsSnapshot.Counter] = []
    @State private var route = ""

    var body: some View {
        List {
            Section("Glasses") {
                row("Registration", glasses.registrationState.logName, id: "diagnostics.registration")
                row("Devices", "\(glasses.connectedDeviceCount)", id: "diagnostics.devices")
                row("Session", glasses.sessionState?.description ?? "none")
                row("Streaming", glasses.isStreaming ? "yes" : "no")
                if let state = monitor.state {
                    Text(GlassesStateMonitor.summary(state))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if let problem = glasses.blockingProblem {
                    Label(problem.message, systemImage: "xmark.octagon.fill")
                        .foregroundStyle(.red)
                }
            }

            Section("OpenClaw") {
                row("Connection", DiagnosticsSnapshot.connectionKind(openClaw.connectionState))
                row("Paired", GatewayService.shared.isPaired ? "yes" : "no")
            }

            Section {
                ForEach(Array(pocketMode.diagnosticLines.enumerated()), id: \.offset) { _, line in
                    Text(line).font(.footnote)
                }
            } header: {
                Text("Voice")
            } footer: {
                Text("Times count from the end of your speech.")
            }

            Section("Audio route") {
                Text(route.isEmpty ? "–" : route)
                    .font(.footnote)
            }

            Section("Counters since launch") {
                if counters.isEmpty {
                    Text("Nothing counted yet").foregroundStyle(.secondary)
                }
                ForEach(counters) { counter in
                    row(counter.name, "\(counter.value)")
                }
            }

            Section {
                ShareLink(
                    item: DiagnosticsExport(summary: snapshot.text),
                    preview: SharePreview("OpenVision OC diagnostics")
                ) {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .accessibilityIdentifier("diagnostics.export")
            } footer: {
                Text("A text file with the lines below and the log kept on this phone (at most 512 KB). "
                     + "Transcripts, links and ids are left out.")
            }

            Section("Recent events") {
                if events.isEmpty {
                    Text("No events yet").foregroundStyle(.secondary)
                }
                ForEach(events.reversed()) { event in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(event.date.formatted(date: .omitted, time: .standard)) · \(event.category)")
                            .font(.caption2)
                            .foregroundStyle(event.level == OCLog.Level.error.rawValue ? Color.red : Color.secondary)
                        Text(event.text)
                            .font(.caption.monospaced())
                    }
                }
            }
        }
        .navigationTitle("Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            // The log fills from any thread; refresh while the screen is open.
            while !Task.isCancelled {
                refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var snapshot: DiagnosticsSnapshot {
        DiagnosticsSnapshot(
            build: BuildInfo.current,
            registration: glasses.registrationState.logName,
            devices: glasses.connectedDeviceCount,
            session: glasses.sessionState?.description ?? "none",
            streaming: glasses.isStreaming,
            glassesState: monitor.state.map { GlassesStateMonitor.summary($0) },
            blockingProblem: glasses.blockingProblem?.kind,
            connection: DiagnosticsSnapshot.connectionKind(openClaw.connectionState),
            paired: GatewayService.shared.isPaired,
            audioRoute: route,
            counters: counters,
            voice: pocketMode.diagnosticLines
        )
    }

    private func refresh() {
        events = OCLog.store.recentEvents()
        counters = OCLog.store.counterValues().map { DiagnosticsSnapshot.Counter(name: $0.name, value: $0.value) }
        let session = AVAudioSession.sharedInstance()
        route = "\(Diagnostics.routeSummary(session.currentRoute)); category \(session.category.rawValue), "
            + "mode \(session.mode.rawValue)"
    }

    private func row(_ title: String, _ value: String, id: String? = nil) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier(id ?? "")
        }
    }
}

/// What Export writes before the log: the screen's values.
struct DiagnosticsSnapshot {
    struct Counter: Identifiable, Equatable {
        let name: String
        let value: Int
        var id: String { name }
    }

    var build: String
    var registration: String
    var devices: Int
    var session: String
    var streaming: Bool
    var glassesState: String?
    var blockingProblem: String?
    var connection: String
    var paired: Bool
    var audioRoute: String
    var counters: [Counter]
    /// Pocket mode's recognizer, counts and timings.
    var voice: [String] = []

    var text: String {
        var lines = [
            "OpenVision OC diagnostics",
            "Build: \(build)",
            "iOS: \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "Device: \(Self.modelIdentifier)",
            "",
            "Glasses registration: \(registration)",
            "Glasses devices: \(devices)",
            "Glasses session: \(session)",
            "Glasses streaming: \(streaming ? "yes" : "no")",
            "Glasses state: \(glassesState ?? "unknown")",
            "Glasses blocked: \(blockingProblem ?? "no")",
            "OpenClaw connection: \(connection)",
            "OpenClaw paired: \(paired ? "yes" : "no")",
            "Audio route: \(audioRoute)",
            "",
            "Counters since launch:"
        ]
        lines += counters.isEmpty ? ["  none"] : counters.map { "  \($0.name): \($0.value)" }
        if !voice.isEmpty {
            lines += ["", "Voice:"] + voice.map { "  \($0)" }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// The connection's kind only: a failure's text can carry the gateway's address.
    static func connectionKind(_ state: AIConnectionState) -> String {
        switch state {
        case .disconnected: return "disconnected"
        case .connecting: return "connecting"
        case .connected: return "connected"
        case .reconnecting(let attempt): return "reconnecting (attempt \(attempt))"
        case .suspended: return "suspended"
        case .failed: return "failed"
        }
    }

    /// Such as "iPhone14,7": the model, which names no one.
    static var modelIdentifier: String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { bytes in
            String(bytes: bytes.prefix { $0 != 0 }, encoding: .utf8) ?? "unknown"
        }
    }
}

/// The exported text file: the snapshot, then the redacted log on the device.
struct DiagnosticsExport: Transferable {
    let summary: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .plainText) { export in
            SentTransferredFile(try export.writeFile())
        }
    }

    func writeFile() throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenVisionOC-diagnostics-\(formatter.string(from: Date())).txt")
        let text = summary + "\nLog (oldest first):\n" + OCLog.store.logText()
        try Data(text.utf8).write(to: url, options: .atomic)
        return url
    }
}
