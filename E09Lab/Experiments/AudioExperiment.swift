import E09Core
import Foundation

// MARK: - E5 — Classic audio (A2DP) together with BLE

/// Plays a tone to the glasses over classic Bluetooth while BLE photos and the BLE microphone run, and checks that
/// audio survives.
///
/// ## Questions it answers
/// 1. Does the glasses' `DEVICE_CONNECT_A2DP` command (`0x68`) make iOS bring up the classic link by itself, or must the
///    user pair in *Settings → Bluetooth*? (Pairing a classic device is impossible from an app on iOS.)
/// 2. What does `AVAudioSession` report for the route (A2DP output? HFP?), and does it change when the session also
///    records?
/// 3. **Does the failure documented in MentraOS (#1233: a BLE photo transfer during A2DP playback silenced the audio
///    until a reboot) occur on an iPhone?** It did not occur on macOS (two valid runs).
///
/// ## What you have to do
/// Pair the glasses in iOS Settings first and select them as output with the route button on this screen. The
/// experiment then asks you what you *hear*, because audio continuity cannot be measured from software: answer
/// honestly, and say "no" if the tone did not come out of the glasses.
///
/// ## Side effects
/// Photos taken here are `0x31` previews (nothing is stored on the glasses). Tones are played at moderate volume.
enum AudioExperiment {

    static let spec = ExperimentSpec(
        id: "audio",
        title: "E5 · A2DP with BLE traffic",
        summary: "Classic-Bluetooth playback to the glasses while BLE photos and the microphone run; route behaviour on iOS.",
        instructions: "First pair the glasses in iOS Settings → Bluetooth and select them with the route button below. Keep the phone volume moderate. You will be asked what you hear.",
        parameters: [
            ExperimentParameter(key: "toneSeconds", label: "Tone length", unit: "s", defaultValue: 90, range: 40...300, step: 10),
        ],
        body: run)

    @MainActor
    static func run(_ context: ExperimentContext) async {
        let report = context.report
        let env = context.environment
        guard context.requireConnection() else { return }

        env.audio.configurePlayback()
        report.set("routeInitial", env.audio.snapshot())

        // 1. Does 0x68 change the route?
        context.progress("Sending DEVICE_CONNECT_A2DP (0x68) and watching the audio route for 15 s…")
        let changesBefore = env.audio.changes.count
        let acknowledged = await env.ble.request(E09.Command.connectA2dp, payload: [E09.Param.none], timeout: 5) != nil
        report.set("connectA2dpAcknowledged", acknowledged)
        try? await Task.sleep(nanoseconds: 15_000_000_000)
        env.audio.refresh()
        report.set("routeAfterConnectCommand", env.audio.snapshot())
        report.set("routeChangesAfterConnectCommand", Array(env.audio.changes.dropFirst(changesBefore)))
        let a2dpAfterCommand = env.audio.outputs.contains(where: \.isA2DP)
        report.note("A2DP output present after 0x68: \(a2dpAfterCommand)")

        // 2. Ask the tester to make sure the glasses are the selected output.
        let ready = await context.ask("Are the glasses selected as the audio OUTPUT now (route button / Control Centre)? Answer yes only if they are.")
        guard ready == true else {
            report.verdict(.inconclusive, "the glasses are not the selected audio output: pair them in Settings and select them, then rerun")
            return
        }
        env.audio.refresh()
        report.set("routeSelected", env.audio.snapshot())

        // 3. Pre-flight: the tone must be heard on the glasses BEFORE any BLE activity, otherwise a later silence says nothing.
        context.progress("Phase 0: a 3 s tone before any BLE activity…")
        await env.audio.playTone(frequency: 660, seconds: 3)
        let preAudible = await context.ask("Did you hear that tone on the GLASSES (not on the phone speaker)?")
        report.set("preBleToneAudible", preAudible)
        guard preAudible == true else {
            report.verdict(.inconclusive, "audio does not reach the glasses even before BLE activity: fix the route and rerun; this is NOT evidence about A2DP/BLE coexistence")
            return
        }

        // 4. Baseline: previews in silence.
        context.progress("Phase A: 3 BLE previews in silence…")
        let baseline = await takePreviews(context, count: 3)
        report.set("baseline", ["ok": baseline.ok, "totalSeconds": Stats.summary(baseline.totals)])

        // 5. Phase B: previews while a tone plays.
        context.progress("Phase B: 3 BLE previews WHILE a tone plays — listen for cuts")
        let toneSeconds = context.value("toneSeconds")
        let toneTask = Task { @MainActor in await env.audio.playTone(frequency: 440, seconds: toneSeconds) }
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        let during = await takePreviews(context, count: 3)
        let glitchPhotos = await context.ask("Did the tone cut out, stutter or stop during the photo transfers?")
        report.set("duringPlayback", ["ok": during.ok, "totalSeconds": Stats.summary(during.totals), "operatorHeardGlitch": glitchPhotos as Any])

        // 6. Phase C: microphone stream while the tone keeps playing.
        context.progress("Phase C: BLE microphone for 20 s while the tone continues…")
        var packets = 0
        let token = env.ble.addObserver { notification in
            if case .command(let frame, _) = notification, frame.command == E09.Command.receiveVoiceData { packets += 1 }
        }
        _ = await env.ble.send(E09.Command.startVoiceRecognition, payload: [E09.Param.none])
        try? await Task.sleep(nanoseconds: 20_000_000_000)
        _ = await env.ble.send(E09.Command.stopVoiceRecognition, payload: [E09.Param.none])
        env.ble.removeObserver(token)
        let glitchMic = await context.ask("Did the tone glitch while the microphone stream was active?")
        let micRate = Double(packets) / 20
        report.set("micDuringPlayback", ["packetsPerSecond": micRate, "operatorHeardGlitch": glitchMic as Any])
        report.set("routeDuringPlayback", env.audio.snapshot())

        // 7. Phase D: recovery.
        env.audio.stop()
        toneTask.cancel()
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        context.progress("Phase D: a short tone to check that audio still works…")
        await env.audio.playTone(frequency: 880, seconds: 3)
        let recovered = await context.ask("Did you hear that short tone on the glasses?")
        report.set("audioRecovered", recovered)

        // 8. Observation only: what does the route become when the session also records (HFP)?
        env.audio.configurePlayAndRecordWithBluetooth()
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        report.set("routeWithPlayAndRecord", env.audio.snapshot())
        env.audio.configurePlayback()
        report.set("routeChanges", env.audio.changes)

        // Verdicts (same logic as the macOS probe).
        if recovered == false { report.verdict(.fail, "audio did not recover after BLE activity: the MentraOS #1233 failure class") }
        if glitchPhotos == true || glitchMic == true { report.verdict(.warn, "audible glitches while BLE transfers or the microphone ran alongside A2DP") }
        if during.ok < baseline.ok { report.verdict(.warn, "BLE preview success dropped from \(baseline.ok)/3 to \(during.ok)/3 under A2DP load") }
        if !(40...60).contains(micRate) { report.verdict(.warn, String(format: "microphone rate %.1f packets/s during playback is outside 40–60", micRate)) }
        if recovered == nil || glitchPhotos == nil || glitchMic == nil { report.verdict(.inconclusive, "an answer was missing") }
        if !report.hasVerdicts { report.verdict(.pass, "no audible glitch, audio recovered, BLE intact") }
        report.note("Android and the call-profile (HFP) behaviour in a real call are not covered here")
    }

    @MainActor
    private static func takePreviews(_ context: ExperimentContext, count: Int) async -> (ok: Int, totals: [Double]) {
        var ok = 0
        var totals: [Double] = []
        for _ in 0..<count {
            let preview = await context.environment.photos.takePreview()
            if preview.photo != nil, let total = preview.totalSeconds { ok += 1; totals.append(total) }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
        }
        return (ok, totals)
    }
}
