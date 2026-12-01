import E09Core
import Foundation
import UIKit

// MARK: - E2 — Microphone stream (and background endurance)

/// Holds the BLE microphone stream open and measures its continuity — optionally while the app is in the background.
///
/// ## Questions it answers
/// 1. Does the stream (50 packets/s of 40 bytes, 16 kHz Opus) stay continuous on an iPhone as it did on a Mac
///    (four 5-minute runs without a stall)?
/// 2. **Does it survive the app being in the background or the phone being locked?** The app declares the
///    `bluetooth-central` background mode, so iOS should wake it for each notification; whether that holds for a
///    stream this fast, and for how long, is unknown.
///
/// ## How to run the background variant
/// Set the duration (for example 300 s), set *Keep screen awake* to 0, press Run, then **lock the phone** (or switch
/// to another app) and come back after the duration. The report then shows how many packets arrived while the app
/// was not active and the largest gap. If iOS killed the app meanwhile, the partial report written every 10 s remains
/// in the Files app (`"complete": false`).
///
/// ## What it measures
/// Packets per second (per-second histogram built from arrival times, not from timers, because timers are
/// suspended in the background), largest gap, stalls longer than one second, Opus decode failures, decoded samples,
/// packets received while inactive, disconnections during the run, and the battery before and after.
enum MicrophoneExperiment {

    static let spec = ExperimentSpec(
        id: "microphone",
        title: "E2 · Microphone stream",
        summary: "Continuity of the BLE microphone stream, in the foreground or while the phone is locked.",
        instructions: "For the background test: set 'Keep screen awake' to 0, press Run, lock the phone, come back after the duration. The glasses stream audio from their own microphone; nothing is recorded to disk.",
        parameters: [
            ExperimentParameter(key: "durationSeconds", label: "Duration", unit: "s", defaultValue: 60, range: 10...3_600, step: 10),
            ExperimentParameter(key: "keepScreenAwake", label: "Keep screen awake", unit: "0/1", defaultValue: 1, range: 0...1, step: 1),
        ],
        body: run)

    /// State shared between the packet observer and the main loop.
    private final class Counters {
        var packets = 0
        var bytes = 0
        var decodeFailures = 0
        var samples = 0
        var packetsWhileInactive = 0
        var firstPacket: TimeInterval?
        var lastPacket: TimeInterval?
        var maxGap = 0.0
        var stalls: [(startedAt: Double, seconds: Double)] = []
        var perSecond: [Int: Int] = [:]
        var lastPartialSecond = -1
    }

    @MainActor
    static func run(_ context: ExperimentContext) async {
        let report = context.report
        let env = context.environment
        guard context.requireConnection() else { return }

        let duration = context.value("durationSeconds")
        UIApplication.shared.isIdleTimerDisabled = context.value("keepScreenAwake") >= 1
        defer { UIApplication.shared.isIdleTimerDisabled = false }

        guard let decoder = try? OpusMicDecoder() else {
            report.verdict(.fail, "could not create the Opus decoder")
            return
        }

        let batteryBefore = (await env.ble.request(E09.Command.getBattery, payload: [E09.Param.none], timeout: 3))
            .flatMap { BatteryStatus.decode($0.payload) }?.percent
        let disconnectsBefore = env.ble.disconnectCount
        let counters = Counters()
        let origin = ProcessInfo.processInfo.systemUptime

        func snapshot(final: Bool) {
            let seconds = counters.perSecond.values.map(Double.init)
            report.set("packets", counters.packets)
            report.set("payloadBytes", counters.bytes)
            report.set("decodeFailures", counters.decodeFailures)
            report.set("decodedSamples", counters.samples)
            report.set("packetsWhileAppNotActive", counters.packetsWhileInactive)
            report.set("maxGapSeconds", counters.maxGap)
            report.set("stalls", counters.stalls.map { ["atSeconds": $0.startedAt, "seconds": $0.seconds] })
            report.set("packetsPerSecond", Stats.summary(seconds))
            report.set("appStateTimeline", env.background.timeline(since: origin))
            report.set("networkTimeline", env.network.timeline(since: origin))
            if !final { _ = report.write(final: false) }
        }

        // Packet observer: runs on every notification, including those that wake the app in the background.
        let token = env.ble.addObserver { notification in
            guard case .command(let frame, let uptime) = notification, frame.command == E09.Command.receiveVoiceData else { return }
            counters.packets += 1
            counters.bytes += frame.payload.count
            if !env.background.isActive { counters.packetsWhileInactive += 1 }
            if let pcm = try? decoder.decode(packet: frame.payload) { counters.samples += pcm.count } else { counters.decodeFailures += 1 }
            if let last = counters.lastPacket {
                let gap = uptime - last
                counters.maxGap = max(counters.maxGap, gap)
                if gap > 1 { counters.stalls.append((last - origin, gap)) }
            } else {
                counters.firstPacket = uptime
            }
            counters.lastPacket = uptime
            let second = Int(uptime - origin)
            counters.perSecond[second, default: 0] += 1
            // Partial report every 10 s of stream, written from the packet path so it still happens in the background.
            if second % 10 == 0, second != counters.lastPartialSecond {
                counters.lastPartialSecond = second
                snapshot(final: false)
            }
        }
        defer { env.ble.removeObserver(token) }

        context.progress("Starting the microphone stream (0x57) for \(Int(duration)) s…")
        _ = await env.ble.send(E09.Command.startVoiceRecognition, payload: [E09.Param.none])
        var restarted = false
        let started = ProcessInfo.processInfo.systemUptime
        while ProcessInfo.processInfo.systemUptime - started < duration, !context.isCancelled {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            let elapsed = ProcessInfo.processInfo.systemUptime - started
            context.progress(String(format: "t=%.0f s · %d packets · max gap %.2f s · %d while inactive", elapsed, counters.packets, counters.maxGap, counters.packetsWhileInactive))
            // One automatic restart if the stream died, like the macOS tool (never more than one: a stream that
            // needs repeated restarts is itself a finding).
            if !restarted, let last = counters.lastPacket, ProcessInfo.processInfo.systemUptime - last > 5 {
                restarted = true
                report.note("stream silent for more than 5 s at t=\(Int(elapsed)) s: sending one restart (0x57)")
                _ = await env.ble.send(E09.Command.startVoiceRecognition, payload: [E09.Param.none])
            }
        }
        _ = await env.ble.send(E09.Command.stopVoiceRecognition, payload: [E09.Param.none])
        try? await Task.sleep(nanoseconds: 500_000_000)

        let ranFor = ProcessInfo.processInfo.systemUptime - started
        let batteryAfter = (await env.ble.request(E09.Command.getBattery, payload: [E09.Param.none], timeout: 3))
            .flatMap { BatteryStatus.decode($0.payload) }?.percent
        snapshot(final: true)
        report.set("ranSeconds", ranFor)
        report.set("requestedSeconds", duration)
        report.set("restartAttempts", restarted ? 1 : 0)
        report.set("disconnectsDuringRun", env.ble.disconnectCount - disconnectsBefore)
        report.set("batteryBeforePercent", batteryBefore)
        report.set("batteryAfterPercent", batteryAfter)
        report.set("backgroundRestoredByIOS", env.ble.restoredByIOS)

        // Verdicts, with the thresholds of the macOS tool (50 packets/s expected: one 20 ms Opus frame per packet).
        if env.ble.disconnectCount > disconnectsBefore {
            report.verdict(.fail, "the BLE link dropped \(env.ble.disconnectCount - disconnectsBefore) time(s) during the stream")
        } else if counters.packets == 0 {
            report.verdict(.fail, "0x57 did not start any audio stream")
        } else {
            if !counters.stalls.isEmpty {
                report.verdict(restarted ? .warn : .fail, "\(counters.stalls.count) stall(s) longer than 1 s, largest \(String(format: "%.1f", counters.maxGap)) s")
            }
            let median = Stats.percentile(counters.perSecond.values.map(Double.init), 0.5) ?? 0
            if !(40...60).contains(median) { report.verdict(.warn, "median \(Int(median)) packets/s is outside 40–60 (50 expected)") }
            if counters.decodeFailures > 0 {
                let ratio = Double(counters.decodeFailures) / Double(counters.packets)
                report.verdict(ratio > 0.01 ? .fail : .warn, "\(counters.decodeFailures) Opus decode failure(s) (\(String(format: "%.2f", ratio * 100)) %)")
            }
            if ranFor < duration - 5 { report.verdict(.warn, "ended early after \(Int(ranFor)) s of \(Int(duration)) s") }
            if counters.packetsWhileInactive > 0 {
                report.note("\(counters.packetsWhileInactive) packet(s) arrived while the app was not active: the stream does continue in the background")
            }
            if !report.hasVerdicts { report.verdict(.pass, "stream held \(Int(ranFor)) s, \(counters.packets) packets, no stall or decode error") }
        }
    }
}
