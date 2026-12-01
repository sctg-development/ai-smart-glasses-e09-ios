import Foundation
import Network
import Observation

// MARK: - Network path timeline

/// Records every change of the phone's network path with a timestamp.
///
/// Why: when the phone joins the glasses' access point (which has no internet), iOS may keep using cellular for
/// everything else, may drop the access point after a while ("no internet" heuristics), and has to switch back to
/// the previous Wi-Fi afterwards. None of that is visible from the join call itself, so the Wi-Fi experiment
/// stores this timeline in its report.
@MainActor
@Observable
final class NetworkWatcher {

    /// One observed path.
    struct Sample: Equatable {
        /// `ProcessInfo.systemUptime` when the change was reported.
        let uptime: TimeInterval
        /// `satisfied`, `unsatisfied` or `requiresConnection`.
        let status: String
        /// Interface types in use, e.g. `["wifi", "cellular"]`.
        let interfaces: [String]
        /// Whether iOS considers the path expensive (cellular) or constrained (Low Data Mode).
        let expensive: Bool
        let constrained: Bool

        var summary: String { "\(status) [\(interfaces.joined(separator: ","))]\(expensive ? " expensive" : "")\(constrained ? " constrained" : "")" }
    }

    /// Most recent path.
    private(set) var current: Sample?
    /// Every change since the watcher started.
    private(set) var history: [Sample] = []

    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private var started = false

    /// Starts monitoring (idempotent).
    func start() {
        guard !started else { return }
        started = true
        monitor.pathUpdateHandler = { [weak self] path in
            let types: [(NWInterface.InterfaceType, String)] = [(.wifi, "wifi"), (.cellular, "cellular"), (.wiredEthernet, "ethernet"), (.other, "other")]
            let interfaces = types.filter { path.usesInterfaceType($0.0) }.map(\.1)
            let status: String
            switch path.status {
            case .satisfied: status = "satisfied"
            case .unsatisfied: status = "unsatisfied"
            case .requiresConnection: status = "requiresConnection"
            @unknown default: status = "unknown"
            }
            let sample = Sample(uptime: ProcessInfo.processInfo.systemUptime, status: status, interfaces: interfaces,
                                expensive: path.isExpensive, constrained: path.isConstrained)
            Task { @MainActor in
                self?.current = sample
                self?.history.append(sample)
            }
        }
        monitor.start(queue: DispatchQueue(label: "e09lab.network-watcher"))
    }

    /// The history since `uptime` as JSON-friendly dictionaries with times relative to `uptime`.
    func timeline(since uptime: TimeInterval) -> [[String: Any]] {
        history.filter { $0.uptime >= uptime }.map {
            ["t": $0.uptime - uptime, "path": $0.summary]
        }
    }
}
