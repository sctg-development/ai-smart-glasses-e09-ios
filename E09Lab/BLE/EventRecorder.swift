import E09Core
import Foundation
import Observation

// MARK: - Live event recorder

/// Records what the glasses report on their own (button, touch, battery, thumbnail counts, recordings).
///
/// It exists for the **button and touch experiments**: on the tested unit the physical button produces distinct
/// signatures over BLE (`ACTION_SYNC{isTakePhoto}` + `TAKE_PHOTO` ack + thumbnail-count push for one press, `isTakeVideo`
/// for two, `isTakeAudio` for three), but the stop of a recording produces no event of its own. The recorder lets a
/// tester repeat gestures and see exactly what arrives, with timestamps, on an iPhone.
///
/// The microphone stream (50 frames/s) is deliberately not recorded.
@MainActor
@Observable
final class EventRecorder {

    /// One recorded event.
    struct Line: Identifiable {
        let id = UUID()
        /// Seconds since the recorder was cleared (or created).
        let t: TimeInterval
        let text: String
    }

    private(set) var lines: [Line] = []
    /// Pauses recording without losing the lines already captured.
    var paused = false
    /// Hide the periodic `BATTERY_PUSH` (it arrives by itself, about twice in 30 s).
    var hideBatteryPushes = true

    @ObservationIgnored private var origin = ProcessInfo.processInfo.systemUptime
    @ObservationIgnored private var token: UUID?

    /// Starts observing `ble`.
    func attach(to ble: BLEManager) {
        token = ble.addObserver { [weak self] notification in
            guard let self, !self.paused else { return }
            switch notification {
            case .command(let frame, let uptime):
                if frame.command == E09.Command.receiveVoiceData { return }
                if frame.command == E09.Command.batteryPush, self.hideBatteryPushes { return }
                self.append(CommandNames.describe(frame), at: uptime)
            case .file(let frame, let uptime):
                self.append("FILE_FRAME 0x\(String(format: "%02X", frame.command)) (\(frame.payload.count) bytes)", at: uptime)
            case .standardBattery(let level):
                self.append("STANDARD_BATTERY \(level)%", at: ProcessInfo.processInfo.systemUptime)
            case .connectionLost(let reason):
                self.append("DISCONNECTED \(reason ?? "")", at: ProcessInfo.processInfo.systemUptime)
            }
        }
    }

    private func append(_ text: String, at uptime: TimeInterval) {
        lines.append(Line(t: uptime - origin, text: text))
        if lines.count > 500 { lines.removeFirst(lines.count - 500) }
    }

    /// Empties the list and restarts the clock at zero.
    func clear() {
        lines.removeAll()
        origin = ProcessInfo.processInfo.systemUptime
    }

    /// Saves the current lines as a JSON report and returns its URL.
    func save(log: LabLog) -> URL? {
        let report = ExperimentReport(experiment: "events", log: log)
        report.set("events", lines.map { ["t": $0.t, "event": $0.text] })
        report.note("\(lines.count) event(s) recorded by the tester")
        report.verdict(.pass, "recording saved")
        return report.write()
    }
}
