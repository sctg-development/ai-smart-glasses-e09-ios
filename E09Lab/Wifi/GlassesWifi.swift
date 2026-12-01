import E09Core
import Foundation
import NetworkExtension

// MARK: - Joining the glasses' access point and talking to their server

/// How a join attempt ended.
enum WifiJoinResult: Equatable {
    /// The system joined the network (the user tapped "Join" if a prompt was shown).
    case joined
    /// The phone was already on that network (`NEHotspotConfigurationError.alreadyAssociated`): also a success.
    case alreadyAssociated
    /// The user declined the system prompt.
    case userDenied
    /// Anything else; `code` is the `NEHotspotConfigurationError` raw value (8 is `internal`, the error that the
    /// MentraOS tracker reports as "code 8").
    case failed(code: Int, message: String)

    var succeeded: Bool { self == .joined || self == .alreadyAssociated }
}

/// Everything that touches the glasses' Wi-Fi: joining the access point with `NEHotspotConfiguration`, waiting for
/// the HTTP server, listing and downloading files.
///
/// ## What is being measured, and why it matters
/// The access point takes about 18–20 s after the open command to start beaconing (measured with CoreWLAN on a Mac).
/// On iOS the join goes through `NEHotspotConfigurationManager`, which shows a **system "Join Wi-Fi network?" prompt**
/// to the user. Whether that prompt appears every time, how long the join takes and whether iOS drops the network
/// because it has no internet are exactly the unknowns this class exists to measure (the MentraOS tracker documents
/// the prompt as unavoidable and the join as its most failure-prone path).
///
/// All HTTP traffic uses an ephemeral session with **cellular access disabled**, so a request can only leave over
/// Wi-Fi: if it works, it provably went to the glasses' access point.
@MainActor
final class GlassesWifi {

    private let log: LabLog
    private let session: URLSession

    init(log: LabLog) {
        self.log = log
        let configuration = URLSessionConfiguration.ephemeral
        configuration.allowsCellularAccess = false                    // force the Wi-Fi interface
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 60
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration)
    }

    // MARK: Joining

    /// Asks iOS to join the access point.
    ///
    /// The call returns when the system finished (or refused) the join. If the user has to tap "Join" in the
    /// system prompt, the returned duration includes their reaction time, which is itself a measurement.
    ///
    /// - Parameters:
    ///   - ssid: the SSID announced over BLE (`DH-TwI-…` on the tested unit).
    ///   - passphrase: the fixed access-point password.
    ///   - joinOnce: if `true`, iOS forgets the network when the app is closed or after a short time; if `false`, the
    ///     configuration persists until ``leave(ssid:)`` (this is what MentraOS' `GlassesHotspotNetwork` uses).
    /// - Returns: how it ended and how long it took.
    func join(ssid: String, passphrase: String, joinOnce: Bool) async -> (result: WifiJoinResult, seconds: Double) {
        let configuration = NEHotspotConfiguration(ssid: ssid, passphrase: passphrase, isWEP: false)
        configuration.joinOnce = joinOnce
        let started = ProcessInfo.processInfo.systemUptime
        let error: Error? = await withCheckedContinuation { continuation in
            NEHotspotConfigurationManager.shared.apply(configuration) { continuation.resume(returning: $0) }
        }
        let seconds = ProcessInfo.processInfo.systemUptime - started
        guard let error else {
            log.log("wifi", String(format: "join call succeeded after %.1f s", seconds))
            return (.joined, seconds)
        }
        let nsError = error as NSError
        if nsError.domain == NEHotspotConfigurationErrorDomain, let code = NEHotspotConfigurationError(rawValue: nsError.code) {
            switch code {
            case .alreadyAssociated:
                log.log("wifi", String(format: "already associated (after %.1f s)", seconds))
                return (.alreadyAssociated, seconds)
            case .userDenied:
                log.warn("wifi", "the user declined the join prompt")
                return (.userDenied, seconds)
            default:
                break
            }
        }
        log.warn("wifi", "join failed: domain \(nsError.domain) code \(nsError.code): \(nsError.localizedDescription)")
        return (.failed(code: nsError.code, message: nsError.localizedDescription), seconds)
    }

    /// Removes the saved configuration, which makes iOS leave the access point and return to the previous network.
    func leave(ssid: String) {
        NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: ssid)
        log.log("wifi", "configuration for \(ssid) removed")
    }

    /// The SSID the phone is connected to now, or `nil` (not on Wi-Fi, or no Location permission, or the
    /// `wifi-info` entitlement is missing).
    func currentSSID() async -> String? {
        await withCheckedContinuation { continuation in
            NEHotspotNetwork.fetchCurrent { continuation.resume(returning: $0?.ssid) }
        }
    }

    // MARK: HTTP

    /// Polls the file list until the glasses' server answers.
    ///
    /// - Parameter timeout: seconds to keep trying (the server answered 2.9 s after the join on the tested unit).
    /// - Returns: seconds until the first answer, the request's own duration and the parsed list, or `nil` on timeout.
    func waitForServer(timeout: TimeInterval) async -> (readySeconds: Double, requestSeconds: Double, files: [GlassesFile])? {
        let started = ProcessInfo.processInfo.systemUptime
        let url = URL(string: E09.Wifi.baseURL + E09.Wifi.fileListPath)!
        while ProcessInfo.processInfo.systemUptime - started < timeout {
            let attempt = ProcessInfo.processInfo.systemUptime
            if let (data, response) = try? await session.data(from: url),
               (response as? HTTPURLResponse)?.statusCode == 200,
               let text = String(data: data, encoding: .utf8) {
                let now = ProcessInfo.processInfo.systemUptime
                return (now - started, now - attempt, GlassesFileListParser.parse(text))
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        return nil
    }

    /// Downloads one file from the glasses' server.
    ///
    /// - Returns: the bytes and the duration, or `nil` if the request failed.
    func download(_ file: GlassesFile) async -> (data: Data, seconds: Double)? {
        guard let url = URL(string: E09.Wifi.baseURL + file.name) else { return nil }
        let started = ProcessInfo.processInfo.systemUptime
        guard let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return (data, ProcessInfo.processInfo.systemUptime - started)
    }
}
