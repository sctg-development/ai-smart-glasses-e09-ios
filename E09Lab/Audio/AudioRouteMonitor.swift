import AVFoundation
import E09Core
import Foundation
import Observation

// MARK: - Audio route monitoring and tone playback

/// One audio port (an input or an output of the current route).
struct AudioPortInfo: Identifiable, Equatable {
    /// Unique identifier of the port.
    let id: String
    /// Name shown by iOS (the glasses appear under their classic Bluetooth name once paired).
    let name: String
    /// `AVAudioSession.Port` raw value, e.g. `BluetoothA2DPOutput`, `BluetoothHFP`, `Speaker`, `Receiver`.
    let type: String

    /// Whether the port is a Bluetooth one (A2DP, HFP or LE audio).
    var isBluetooth: Bool { type.localizedCaseInsensitiveContains("bluetooth") }
    /// Whether it is specifically a Bluetooth **A2DP** output, i.e. high-quality stereo playback.
    var isA2DP: Bool { type == AVAudioSession.Port.bluetoothA2DP.rawValue }
    /// Whether it is the hands-free profile (low quality, used when the phone also wants to record from the glasses).
    var isHFP: Bool { type == AVAudioSession.Port.bluetoothHFP.rawValue }
}

/// Watches the phone's audio route and plays test tones.
///
/// ## Why this exists
/// The E09 plays phone audio over **classic Bluetooth (A2DP)**, a separate pairing from the BLE connection used for
/// everything else. On iOS an app cannot pair or connect a classic device itself: the user pairs the glasses once in
/// *Settings → Bluetooth*, after which iOS exposes them as an audio output that the app can only *observe* (and let
/// the user pick with ``RoutePickerView``). The unknowns this class helps to answer, on a real iPhone:
/// * does the glasses' `DEVICE_CONNECT_A2DP` command (`0x68`) bring the classic link up by itself?
/// * what does `AVAudioSession` report (A2DP output? HFP?) and how does it change when BLE traffic runs?
/// * does iOS switch to the low-quality HFP profile when the phone's session also records?
///
/// On macOS, A2DP playback together with BLE photos and the BLE microphone ran without a glitch; none of that is
/// known for iOS.
@MainActor
@Observable
final class AudioRouteMonitor {

    private(set) var outputs: [AudioPortInfo] = []
    private(set) var inputs: [AudioPortInfo] = []
    private(set) var category = ""
    private(set) var mode = ""
    /// Route changes since launch, newest last (`HH:mm:ss reason → outputs`).
    private(set) var changes: [String] = []
    private(set) var isPlaying = false

    @ObservationIgnored private let log: LabLog
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var observation: NSObjectProtocol?

    init(log: LabLog) {
        self.log = log
        observation = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let raw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ?? 0
            MainActor.assumeIsolated { self?.routeChanged(reason: AVAudioSession.RouteChangeReason(rawValue: raw)) }
        }
        refresh()
    }

    // MARK: Session configuration

    /// Playback-only session: the normal configuration for the assistant's replies and the test tones.
    func configurePlayback() {
        configure(.playback, options: [], label: "playback")
    }

    /// A session that also records, with Bluetooth hands-free allowed: the configuration under which iOS may switch
    /// the glasses from A2DP to HFP. Used to *observe* that switch, not for any real recording.
    func configurePlayAndRecordWithBluetooth() {
        // `.allowBluetoothHFP` only exists in the iOS 26 SDK (Xcode 26); older SDKs call the same option
        // `.allowBluetooth`. The two have the same raw value, so the behaviour is identical.
        #if compiler(>=6.2)
        let hfp: AVAudioSession.CategoryOptions = .allowBluetoothHFP
        #else
        let hfp: AVAudioSession.CategoryOptions = .allowBluetooth
        #endif
        configure(.playAndRecord, options: [hfp, .allowBluetoothA2DP], label: "playAndRecord + allowBluetoothHFP/A2DP")
    }

    private func configure(_ category: AVAudioSession.Category, options: AVAudioSession.CategoryOptions, label: String) {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(category, mode: .default, options: options)
            try session.setActive(true)
            log.log("audio", "session configured: \(label)")
        } catch {
            log.error("audio", "could not configure the audio session (\(label)): \(error.localizedDescription)")
        }
        refresh()
    }

    // MARK: Route

    /// Re-reads the current route.
    func refresh() {
        let session = AVAudioSession.sharedInstance()
        let route = session.currentRoute
        outputs = route.outputs.map { AudioPortInfo(id: $0.uid, name: $0.portName, type: $0.portType.rawValue) }
        inputs = route.inputs.map { AudioPortInfo(id: $0.uid, name: $0.portName, type: $0.portType.rawValue) }
        category = session.category.rawValue
        mode = session.mode.rawValue
    }

    private func routeChanged(reason: AVAudioSession.RouteChangeReason?) {
        refresh()
        let time = ISO8601DateFormatter().string(from: Date()).suffix(9).dropLast()
        let description = "\(time) \(Self.describe(reason)) → \(outputs.map { "\($0.name) (\($0.type))" }.joined(separator: ", "))"
        changes.append(description)
        log.log("audio", "route change: \(description)")
    }

    private static func describe(_ reason: AVAudioSession.RouteChangeReason?) -> String {
        switch reason {
        case .newDeviceAvailable: return "new device"
        case .oldDeviceUnavailable: return "device gone"
        case .categoryChange: return "category change"
        case .override: return "override"
        case .wakeFromSleep: return "wake from sleep"
        case .noSuitableRouteForCategory: return "no suitable route"
        case .routeConfigurationChange: return "configuration change"
        default: return "unknown"
        }
    }

    /// JSON-friendly snapshot of the route, for reports.
    func snapshot() -> [String: Any] {
        [
            "category": category, "mode": mode,
            "outputs": outputs.map { ["name": $0.name, "type": $0.type] },
            "inputs": inputs.map { ["name": $0.name, "type": $0.type] },
            "hasA2DPOutput": outputs.contains(where: \.isA2DP),
            "hasHFP": (outputs + inputs).contains(where: \.isHFP),
        ]
    }

    // MARK: Playback

    /// Plays audio data (WAV, MP3, ...) and returns when it ends.
    ///
    /// - Parameters:
    ///   - data: encoded audio.
    ///   - fileTypeHint: e.g. `"wav"` or `"mp3"`, so `AVAudioPlayer` does not have to guess.
    /// - Returns: `false` if the player could not be created or started.
    @discardableResult
    func play(_ data: Data, fileTypeHint: String) async -> Bool {
        configurePlayback()
        do {
            let player = try AVAudioPlayer(data: data, fileTypeHint: fileTypeHint)
            self.player = player
            guard player.prepareToPlay(), player.play() else { return false }
            isPlaying = true
            refresh()
            log.log("audio", String(format: "playing %.1f s on %@", player.duration, outputs.map(\.name).joined(separator: ", ")))
            while player.isPlaying { try? await Task.sleep(nanoseconds: 100_000_000) }
            isPlaying = false
            return true
        } catch {
            log.error("audio", "playback failed: \(error.localizedDescription)")
            isPlaying = false
            return false
        }
    }

    /// Plays a sine tone.
    @discardableResult
    func playTone(frequency: Double, seconds: Double) async -> Bool {
        await play(WAV.tone(frequency: frequency, seconds: seconds), fileTypeHint: "wav")
    }

    /// Stops any playback in progress.
    func stop() {
        player?.stop()
        isPlaying = false
    }
}
