import Foundation
import Observation
import OSLog

// MARK: - Session log

/// One line of the session log.
struct LogEntry: Identifiable, Equatable {
    enum Level: String { case info = "INFO", warning = "WARN", error = "ERROR" }

    let id = UUID()
    /// Wall-clock time of the event.
    let date: Date
    let level: Level
    /// Short origin tag such as `ble`, `wifi`, `mic`, `photo`, `audio`.
    let category: String
    let message: String
}

/// The app-wide log.
///
/// **Why it writes to disk as well as to memory:** several experiments exist to find out what happens when the
/// app is sent to the background or even killed by iOS. A log that lives only in memory would vanish exactly
/// when it is needed, so every line is appended to `Documents/e09lab_reports/session-<date>.log` immediately
/// (the folder is visible in the Files app because the app declares `UIFileSharingEnabled`).
///
/// The in-memory list is capped so that a long microphone soak cannot grow without bound.
@MainActor
@Observable
final class LabLog {

    /// Most recent entries, oldest first (capped at ``capacity``).
    private(set) var entries: [LogEntry] = []

    /// Maximum number of entries kept in memory (the file keeps everything).
    let capacity = 1_500

    /// URL of the log file of this launch.
    let fileURL: URL

    private let logger = Logger(subsystem: "org.eu.sctg-development.e09lab", category: "lab")
    private var handle: FileHandle?
    private let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    init() {
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        fileURL = ReportStore.directory.appendingPathComponent("session-\(stamp).log")
        FileManager.default.createFile(atPath: fileURL.path, contents: nil)
        handle = try? FileHandle(forWritingTo: fileURL)
    }

    /// Appends a line.
    ///
    /// - Parameters:
    ///   - category: origin tag (`ble`, `wifi`, `mic`, ...).
    ///   - message: free text. **Never put API keys or other secrets in it.**
    ///   - level: severity.
    func log(_ category: String, _ message: String, level: LogEntry.Level = .info) {
        let entry = LogEntry(date: Date(), level: level, category: category, message: message)
        entries.append(entry)
        if entries.count > capacity { entries.removeFirst(entries.count - capacity) }
        let line = "\(formatter.string(from: entry.date)) \(level.rawValue) [\(category)] \(message)\n"
        if let data = line.data(using: .utf8) { try? handle?.write(contentsOf: data) }
        switch level {
        case .info: logger.info("[\(category, privacy: .public)] \(message, privacy: .public)")
        case .warning: logger.warning("[\(category, privacy: .public)] \(message, privacy: .public)")
        case .error: logger.error("[\(category, privacy: .public)] \(message, privacy: .public)")
        }
    }

    /// Shorthand for ``log(_:_:level:)`` with warning severity.
    func warn(_ category: String, _ message: String) { log(category, message, level: .warning) }

    /// Shorthand for ``log(_:_:level:)`` with error severity.
    func error(_ category: String, _ message: String) { log(category, message, level: .error) }

    /// Clears the in-memory list (the file is kept).
    func clearDisplay() { entries.removeAll() }
}
