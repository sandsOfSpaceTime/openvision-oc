// OpenVision OC - DiagnosticsLog.swift
// The redacted log on the device (docs/fork/PLAN.md section 4): OCLog's lines, already redacted, in
// two files of at most `maxFileBytes` each (the newest, and the one before it as `.1`), so the log
// never grows past twice that. Also the last `maxEvents` lines in memory and named counters since
// launch, for the Diagnostics screen. Every call is safe from any thread. Foundation only.

import Foundation

final class DiagnosticsLog: @unchecked Sendable {
    struct Event: Identifiable, Equatable {
        let id: Int
        let date: Date
        let level: String
        let category: String
        let text: String
    }

    static let fileName = "diagnostics.log"
    /// Longer lines are cut, so one line can't fill a file.
    static let maxLineCharacters = 1_000

    let directory: URL?
    let maxFileBytes: Int
    let maxEvents: Int

    private let queue = DispatchQueue(label: "openvision.oc.diagnostics")
    private let now: () -> Date
    private let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    // Touched only on `queue`.
    private var events: [Event] = []
    private var nextEventID = 0
    private var counters: [String: Int] = [:]
    private var handle: FileHandle?
    private var fileBytes = 0

    /// `directory` nil keeps everything in memory (no file).
    init(directory: URL?, maxFileBytes: Int = 256 * 1024, maxEvents: Int = 200, now: @escaping () -> Date = Date.init) {
        self.directory = directory
        self.maxFileBytes = maxFileBytes
        self.maxEvents = maxEvents
        self.now = now
    }

    var currentFile: URL? { directory?.appendingPathComponent(Self.fileName) }
    var previousFile: URL? { directory?.appendingPathComponent(Self.fileName + ".1") }

    // MARK: - Writing

    /// Appends one line. `text` must already be redacted: this file is what Export shares.
    func record(level: String, category: String, text: String) {
        let date = now()
        let text = text.count > Self.maxLineCharacters ? String(text.prefix(Self.maxLineCharacters)) + "…" : text
        queue.async {
            let event = Event(id: self.nextEventID, date: date, level: level, category: category, text: text)
            self.nextEventID += 1
            self.events.append(event)
            if self.events.count > self.maxEvents {
                self.events.removeFirst(self.events.count - self.maxEvents)
            }
            self.write(self.line(for: event))
        }
    }

    func count(_ name: String, by amount: Int = 1) {
        queue.async {
            self.counters[name, default: 0] += amount
        }
    }

    /// Waits for every earlier record and count to finish.
    func flush() {
        queue.sync {}
    }

    /// Deletes both files, the lines in memory and the counters (ForgetEverything).
    func clear() {
        queue.sync {
            close()
            for file in [currentFile, previousFile].compactMap({ $0 }) {
                try? FileManager.default.removeItem(at: file)
            }
            events = []
            counters = [:]
        }
    }

    // MARK: - Reading

    /// Newest last.
    func recentEvents() -> [Event] {
        queue.sync { events }
    }

    /// Sorted by name.
    func counterValues() -> [(name: String, value: Int)] {
        queue.sync { counters.sorted { $0.key < $1.key }.map { (name: $0.key, value: $0.value) } }
    }

    /// Both files, oldest line first, or the in-memory lines when there is no file.
    func logText() -> String {
        queue.sync {
            guard let current = currentFile, let previous = previousFile else {
                return events.map(line(for:)).joined()
            }
            try? handle?.synchronize()
            let older = (try? String(contentsOf: previous, encoding: .utf8)) ?? ""
            let newer = (try? String(contentsOf: current, encoding: .utf8)) ?? ""
            return older + newer
        }
    }

    func line(for event: Event) -> String {
        let text = event.text.replacingOccurrences(of: "\n", with: " ")
        return "\(formatter.string(from: event.date)) \(event.level) \(event.category): \(text)\n"
    }

    // MARK: - File (on `queue`)

    private func write(_ line: String) {
        guard let current = currentFile, let previous = previousFile else { return }
        let data = Data(line.utf8)
        if handle == nil { open(current) }
        if fileBytes > 0, fileBytes + data.count > maxFileBytes {
            rotate(current: current, previous: previous)
        }
        guard let handle else { return }
        do {
            try handle.write(contentsOf: data)
            fileBytes += data.count
        } catch {
            close()
        }
    }

    private func open(_ url: URL) {
        let fileManager = FileManager.default
        if let directory {
            try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            Self.excludeFromBackup(directory)
        }
        if !fileManager.fileExists(atPath: url.path) {
            _ = fileManager.createFile(atPath: url.path, contents: nil)
        }
        guard let opened = try? FileHandle(forWritingTo: url) else { return }
        fileBytes = Int((try? opened.seekToEnd()) ?? 0)
        handle = opened
    }

    private func rotate(current: URL, previous: URL) {
        close()
        let fileManager = FileManager.default
        try? fileManager.removeItem(at: previous)
        try? fileManager.moveItem(at: current, to: previous)
        open(current)
    }

    private func close() {
        try? handle?.close()
        handle = nil
        fileBytes = 0
    }

    private static func excludeFromBackup(_ directory: URL) {
        #if os(iOS)
        var url = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        #endif
    }
}
