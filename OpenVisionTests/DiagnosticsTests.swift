// OpenVision OC - DiagnosticsTests.swift
// The fork's logger and the redacted log on the device (OpenVision/OC/Diagnostics; decision 76):
// private values never reach the file or the export, the file stays under its cap, and Export
// writes the screen's values and then the log.

import XCTest
@testable import OpenVision

final class DiagnosticsTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DiagnosticsTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testPrivateValuesStayOutOfTheFile() throws {
        let store = DiagnosticsLog(directory: directory)
        let transcript = "remind me to call Alex at 5"
        let url = "wss://gateway.example.invalid/ws"
        let device = "4F2A-DEVICE-ID"
        OCLog.log(.info, .voice, "Heard \(transcript, privacy: .private) via \(url, privacy: .private)", to: store)
        OCLog.log(.error, .glasses, "Lost \(device, privacy: .private) after \(3) tries: \(GlassesProblem.notConnected.kind, privacy: .public)", to: store)
        store.flush()

        let text = store.logText()
        XCTAssertFalse(text.contains(transcript))
        XCTAssertFalse(text.contains("gateway.example.invalid"))
        XCTAssertFalse(text.contains(device))
        XCTAssertTrue(text.contains("I voice: Heard <private> via <private>"), text)
        XCTAssertTrue(text.contains("E glasses: Lost <private> after 3 tries: notConnected"), text)
    }

    func testAnErrorsTextIsPrivate() {
        struct Failure: LocalizedError {
            var errorDescription: String? { "could not reach https://gateway.example.invalid" }
        }
        let message: OCLogMessage = "Failed: \(error: Failure())"
        XCTAssertFalse(message.redacted.contains("example.invalid"), message.redacted)
        XCTAssertTrue(message.full.contains("example.invalid"))
        XCTAssertTrue(message.redacted.hasSuffix("(<private>)"), message.redacted)
    }

    func testTheLogStaysUnderTwiceItsFileCap() throws {
        let store = DiagnosticsLog(directory: directory, maxFileBytes: 4_096)
        for index in 0..<500 {
            store.record(level: "I", category: "glasses", text: "line \(index) " + String(repeating: "x", count: 60))
        }
        store.flush()

        let current = try XCTUnwrap(store.currentFile), previous = try XCTUnwrap(store.previousFile)
        for file in [current, previous] {
            let size = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int)
            XCTAssertLessThanOrEqual(size, 4_096, file.lastPathComponent)
        }
        let text = store.logText()
        XCTAssertFalse(text.contains("line 0 "), "the oldest lines are gone")
        XCTAssertTrue(text.contains("line 499 "), "the newest line is kept")
    }

    func testRecentEventsAndCounters() {
        let store = DiagnosticsLog(directory: nil, maxEvents: 3)
        for index in 0..<5 {
            store.record(level: "I", category: "app", text: "event \(index)")
        }
        store.count(DiagnosticsCounter.photosCaptured.rawValue)
        store.count(DiagnosticsCounter.photosCaptured.rawValue)
        XCTAssertEqual(store.recentEvents().map(\.text), ["event 2", "event 3", "event 4"])
        XCTAssertEqual(store.counterValues().map(\.value), [2])
    }

    func testExportWritesTheSnapshotThenTheLog() throws {
        let marker = "export-marker-\(UUID().uuidString)"
        OCLog.info(.app, "\(marker, privacy: .public)")
        OCLog.store.flush()
        let snapshot = DiagnosticsSnapshot(
            build: "2.14.0 (1.0)", registration: "registered", devices: 1, session: "started",
            streaming: false, glassesState: nil, blockingProblem: nil, connection: "connected",
            paired: true,
            audioRoute: "in MicrophoneBuiltIn, out Speaker",
            counters: [.init(name: DiagnosticsCounter.photosCaptured.rawValue, value: 2)]
        )

        let url = try DiagnosticsExport(summary: snapshot.text).writeFile()
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertTrue(url.lastPathComponent.hasPrefix("OpenVisionOC-diagnostics-"))
        XCTAssertEqual(url.pathExtension, "txt")
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.hasPrefix("OpenVision OC diagnostics\nBuild: 2.14.0 (1.0)\n"), text)
        XCTAssertTrue(text.contains("Glasses devices: 1\n"))
        XCTAssertTrue(text.contains("  Photos from the glasses: 2\n"))
        XCTAssertTrue(text.contains(marker), "the on-device log follows the snapshot")
    }

    func testTheConnectionStateLeavesOutAFailuresText() {
        XCTAssertEqual(DiagnosticsSnapshot.connectionKind(.failed("wss://gateway.example.invalid refused")), "failed")
        XCTAssertEqual(DiagnosticsSnapshot.connectionKind(.reconnecting(attempt: 2)), "reconnecting (attempt 2)")
        XCTAssertEqual(DiagnosticsSnapshot.connectionKind(.connected), "connected")
    }
}
