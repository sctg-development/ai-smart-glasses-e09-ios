import Foundation
import Observation
import UIKit

// MARK: - Foreground / background tracking

/// Records when the app enters and leaves the foreground.
///
/// The background-Bluetooth question ("does the microphone stream survive when the phone is locked?") can only be
/// answered by correlating packet arrival times with the app's state. This tracker keeps the transitions with
/// timestamps and exposes ``isActive`` so an experiment can count packets received while the app was *not* active.
@MainActor
@Observable
final class BackgroundTracker {

    /// One transition.
    struct Transition: Equatable {
        let uptime: TimeInterval
        let state: String
    }

    /// Whether the app is currently in the foreground.
    private(set) var isActive = true
    /// Every transition since launch.
    private(set) var transitions: [Transition] = []

    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    init(log: LabLog) {
        let center = NotificationCenter.default
        let names: [(Notification.Name, String, Bool)] = [
            (UIApplication.didEnterBackgroundNotification, "background", false),
            (UIApplication.willEnterForegroundNotification, "foreground-pending", false),
            (UIApplication.didBecomeActiveNotification, "active", true),
            (UIApplication.willResignActiveNotification, "inactive", false),
        ]
        for (name, label, active) in names {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isActive = active
                    self.transitions.append(Transition(uptime: ProcessInfo.processInfo.systemUptime, state: label))
                    log.log("app", "app state: \(label)")
                }
            })
        }
    }

    /// The transitions since `uptime`, with times relative to it (for a report).
    func timeline(since uptime: TimeInterval) -> [[String: Any]] {
        transitions.filter { $0.uptime >= uptime }.map { ["t": $0.uptime - uptime, "state": $0.state] }
    }
}
