import Foundation
import UIKit

// MARK: - Report files

/// Where the app writes its output, and a small writer for JSON reports.
///
/// Everything lives under `Documents/e09lab_reports` (JSON reports and logs) and `Documents/e09lab_media`
/// (photos downloaded or received). Both are visible in the Files app and can be shared from the Reports screen.
enum ReportStore {

    /// Folder for reports and logs. Created on first use.
    static var directory: URL {
        folder("e09lab_reports")
    }

    /// Folder for photos.
    static var mediaDirectory: URL {
        folder("e09lab_media")
    }

    private static func folder(_ name: String) -> URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = base.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Files in the report folder, newest first.
    static func listReports() -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return urls.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
    }

    /// Writes a media file (JPEG, ...) and returns its URL.
    @discardableResult
    static func saveMedia(_ data: Data, name: String) -> URL? {
        let url = mediaDirectory.appendingPathComponent(name)
        do { try data.write(to: url); return url } catch { return nil }
    }

    /// Makes a value safe for `JSONSerialization`: `nil` and non-finite numbers become `NSNull`.
    static func jsonValue(_ value: Any?) -> Any {
        guard let value else { return NSNull() }
        if let d = value as? Double, !d.isFinite { return NSNull() }
        return value
    }
}

// MARK: - Experiment report

/// Outcome of one criterion of an experiment.
///
/// `fail` means "blocker confirmed"; `inconclusive` means the measurement itself could not be taken, so it
/// must never be read as a pass. The overall result of a report is its worst verdict.
enum Verdict: Int, Comparable {
    case pass = 0, warn = 1, inconclusive = 2, fail = 3

    static func < (lhs: Verdict, rhs: Verdict) -> Bool { lhs.rawValue < rhs.rawValue }

    var label: String {
        switch self {
        case .pass: return "PASS"
        case .warn: return "WARN"
        case .inconclusive: return "INCONCLUSIVE"
        case .fail: return "FAIL"
        }
    }
}

/// Accumulates the measurements, notes and verdicts of one experiment run and writes them as JSON.
///
/// The format mirrors the macOS research tool's "blocker reports" (`probe`, `timestamp`, `overall`, `notes`,
/// `verdicts` plus free-form measurement keys) so reports from both tools can be compared, and adds a
/// `device` block describing the phone, which matters a lot on iOS (version, model, low-power mode, thermal state).
@MainActor
final class ExperimentReport {
    let experiment: String
    private(set) var data: [String: Any] = [:]
    private(set) var notes: [String] = []
    private(set) var verdicts: [(status: Verdict, detail: String)] = []
    private let started = Date()
    private weak var log: LabLog?

    /// - Parameters:
    ///   - experiment: identifier used in the file name and the `probe` key (`microphone`, `wifi`, ...).
    ///   - log: also receives every note and verdict.
    init(experiment: String, log: LabLog?) {
        self.experiment = experiment
        self.log = log
    }

    /// Stores a measurement under `key` (JSON-safe: `nil` becomes `null`).
    func set(_ key: String, _ value: Any?) { data[key] = ReportStore.jsonValue(value) }

    /// Records a free-text observation.
    func note(_ text: String) {
        notes.append(text)
        log?.log(experiment, text)
    }

    /// Records a verdict.
    func verdict(_ status: Verdict, _ detail: String) {
        verdicts.append((status, detail))
        log?.log(experiment, "\(status.label): \(detail)", level: status >= .inconclusive ? .warning : .info)
    }

    /// The worst verdict so far; a report with no verdict is inconclusive.
    var overall: Verdict { verdicts.map(\.status).max() ?? .inconclusive }

    /// Whether any verdict has been recorded (lets an experiment add a final PASS only when nothing else was said).
    var hasVerdicts: Bool { !verdicts.isEmpty }

    /// Writes `Documents/e09lab_reports/<experiment>_<timestamp>.json` and returns its URL.
    ///
    /// May be called several times during a long run (the same file is rewritten) so that a run killed by iOS
    /// still leaves its partial data; pass `final: false` for those intermediate writes.
    @discardableResult
    func write(final: Bool = true, fileStem: String? = nil) -> URL? {
        var payload = data
        payload["probe"] = experiment
        payload["timestamp"] = ISO8601DateFormatter().string(from: started)
        payload["durationSeconds"] = Date().timeIntervalSince(started)
        payload["complete"] = final
        payload["overall"] = overall.label
        payload["notes"] = notes
        payload["verdicts"] = verdicts.map { ["status": $0.status.label, "detail": $0.detail] }
        payload["device"] = Self.deviceInfo()
        let stem = fileStem ?? "\(experiment)_\(ISO8601DateFormatter().string(from: started).replacingOccurrences(of: ":", with: "-"))"
        let url = ReportStore.directory.appendingPathComponent("\(stem).json")
        guard let json = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) else {
            log?.error(experiment, "could not serialize the report to JSON")
            return nil
        }
        do { try json.write(to: url); return url } catch {
            log?.error(experiment, "could not write the report: \(error.localizedDescription)")
            return nil
        }
    }

    /// Describes the phone and the build, so that a report can be interpreted months later.
    static func deviceInfo() -> [String: Any] {
        var system = utsname()
        uname(&system)
        let machine = withUnsafePointer(to: &system.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
        let info = Bundle.main.infoDictionary ?? [:]
        return [
            "model": machine,
            "systemName": UIDevice.current.systemName,
            "systemVersion": UIDevice.current.systemVersion,
            "appVersion": info["CFBundleShortVersionString"] as? String ?? "?",
            "appBuild": info["CFBundleVersion"] as? String ?? "?",
            "buildCommit": info["E09BuildCommit"] as? String ?? "dev",
            "lowPowerMode": ProcessInfo.processInfo.isLowPowerModeEnabled,
            "thermalState": ProcessInfo.processInfo.thermalState.rawValue,
        ]
    }
}
