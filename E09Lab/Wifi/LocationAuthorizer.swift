import CoreLocation
import Foundation

// MARK: - Location permission

/// Requests the "While Using" location permission.
///
/// iOS only lets an app read the name of the Wi-Fi network it is connected to (`NEHotspotNetwork.fetchCurrent`) if
/// it holds this permission. The app never reads the user's location; the permission is only a gate for the SSID.
/// If the user declines, the Wi-Fi experiment still works but cannot confirm *which* network the phone joined.
@MainActor
final class LocationAuthorizer: NSObject, CLLocationManagerDelegate {

    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<CLAuthorizationStatus, Never>?

    override init() {
        super.init()
        manager.delegate = self
    }

    /// Current authorisation, without prompting.
    var status: CLAuthorizationStatus { manager.authorizationStatus }

    /// Prompts if the status is still undetermined and waits for the answer.
    ///
    /// - Returns: the final status.
    func ensureWhenInUse() async -> CLAuthorizationStatus {
        guard manager.authorizationStatus == .notDetermined else { return manager.authorizationStatus }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            manager.requestWhenInUseAuthorization()
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            guard manager.authorizationStatus != .notDetermined else { return }
            continuation?.resume(returning: manager.authorizationStatus)
            continuation = nil
        }
    }
}
