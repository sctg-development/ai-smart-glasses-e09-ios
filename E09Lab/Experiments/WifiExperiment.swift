import E09Core
import Foundation

// MARK: - E4 — Wi-Fi: join the glasses' access point and fetch the photo

/// The decisive iOS experiment: take a photo, open the glasses' access point, join it with
/// `NEHotspotConfiguration`, list and download the photo, then leave.
///
/// ## Questions it answers
/// 1. **Does iOS show the "Join Wi-Fi network?" prompt every time**, and how long does the join take? (On a Mac with
///    CoreWLAN the join took 18–22 s, almost all of it waiting for the access point to start beaconing.)
/// 2. Does iOS keep the network although it has **no internet**, or does it drop it?
/// 3. Does an HTTP request to `192.168.169.1` work, forced over Wi-Fi (cellular access disabled in the session)?
///    Does the *Local Network* permission prompt appear?
/// 4. Is the file just stored (`TAKE_PHOTO 0x30`) identifiable in the list by its timestamp?
/// 5. How long until the phone is back on its normal Wi-Fi and online?
///
/// ## What you have to do
/// Watch the phone: when the system asks **"Join Wi-Fi network DH-TwI-…?"**, tap *Join*. Allow *Local Network* when
/// asked, and allow *Location While Using* if you want the app to confirm the SSID. The duration of the join call
/// includes your reaction time on the prompt, and that is part of the measurement.
///
/// ## Side effects on the glasses
/// One stored photo and the temporary access point. The session ends with `FILE_DOWNLOAD_FINISH` in its
/// **non-destructive** form (`NOT_CLEAR`); nothing is ever deleted.
enum WifiExperiment {

    static let spec = ExperimentSpec(
        id: "wifi",
        title: "E4 · Wi-Fi join, list and download",
        summary: "iOS prompt, join time, no-internet behaviour, HTTP to the glasses, photo identification, return to normal Wi-Fi.",
        instructions: "Stay at the phone: tap 'Join' when iOS asks to join the glasses' network, and allow Local Network / Location if asked. Stores one photo on the glasses; nothing is deleted.",
        parameters: [
            ExperimentParameter(key: "joinOnce", label: "joinOnce", unit: "0/1", defaultValue: 0, range: 0...1, step: 1),
            ExperimentParameter(key: "downloadRounds", label: "Download rounds", unit: "", defaultValue: 3, range: 1...5, step: 1),
        ],
        body: run)

    @MainActor
    static func run(_ context: ExperimentContext) async {
        let report = context.report
        let env = context.environment
        guard context.requireConnection() else { return }
        let started = ProcessInfo.processInfo.systemUptime

        // 0. Permission for reading the SSID, and the SSID we are on now.
        context.progress("Asking for Location permission (only used to read the Wi-Fi name)…")
        let locationStatus = await env.location.ensureWhenInUse()
        report.set("locationAuthorization", locationStatus.rawValue)
        let previousSSID = await env.wifi.currentSSID()
        report.set("previousSSID", previousSSID)
        report.set("networkAtStart", env.network.current?.summary)
        if previousSSID == nil { report.note("could not read the current SSID (not on Wi-Fi, no Location permission, or the entitlement is missing)") }

        // 1. Take a STORED photo first: the camera cannot be triggered while the access point is up.
        context.progress("Taking a stored photo (0x30) before opening the access point…")
        _ = await env.photos.takePreview()            // the 0x31 preview, for the comparison image; it stores nothing
        let countBefore = await env.photos.thumbnailCountHex()
        let shot = await env.photos.takeStoredPhoto()
        let countAfter = await env.photos.thumbnailCountHex()
        report.set("thumbnailCountHex", ["before": countBefore, "afterStoredShot": countAfter])
        report.set("storedShotAckSeconds", shot.ackSeconds)
        report.set("storedShotCountPushSeconds", shot.countPushSeconds)
        if shot.ackSeconds == nil { report.verdict(.fail, "TAKE_PHOTO 0x30 got no ack: no stored photo to look for") }
        try? await Task.sleep(nanoseconds: 2_000_000_000)             // let the glasses finish writing the file

        // 2. Open the access point; the glasses announce the SSID over BLE.
        context.progress("Opening the access point (0x39)…")
        let opened = ProcessInfo.processInfo.systemUptime
        guard let announce = await env.ble.request(E09.Command.openWifi, payload: [E09.Param.wifiAccessPoint],
                                                   expect: E09.Command.receiveWifiInfo, timeout: 10),
              let ssid = WifiInfo.ssid(from: announce.payload) else {
            report.verdict(.inconclusive, "no SSID announced within 10 s of the open command")
            return
        }
        report.set("ssid", ssid)
        report.set("commandToSSIDSeconds", announce.latency)
        report.note(String(format: "SSID %@ announced after %.2f s", ssid, announce.latency))

        // 3. Join with NEHotspotConfiguration — the iOS prompt appears here. Retry up to 3 times on an internal
        //    error, as MentraOS does (its tracker reports "code 8" failures that succeed on a retry).
        context.progress("Joining \(ssid): TAP 'JOIN' IN THE iOS PROMPT")
        var attempts: [[String: Any]] = []
        var joined = false
        var joinSeconds = 0.0
        let joinStarted = ProcessInfo.processInfo.systemUptime
        for attempt in 1...3 {
            if context.isCancelled { return }
            let outcome = await env.wifi.join(ssid: ssid, passphrase: E09.Wifi.password, joinOnce: context.value("joinOnce") >= 1)
            attempts.append(["attempt": attempt, "result": "\(outcome.result)", "seconds": outcome.seconds])
            if outcome.result.succeeded { joined = true; break }
            if outcome.result == .userDenied { break }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
        }
        joinSeconds = ProcessInfo.processInfo.systemUptime - joinStarted
        report.set("joinAttempts", attempts)
        report.set("joinTotalSeconds", joinSeconds)
        report.set("commandToJoinedSeconds", ProcessInfo.processInfo.systemUptime - opened)
        report.set("networkAfterJoin", env.network.current?.summary)
        let currentSSID = await env.wifi.currentSSID()
        report.set("ssidAfterJoin", currentSSID)
        report.set("joinedSSIDMatches", currentSSID == ssid)

        if joined {
            if joinSeconds > 15 { report.verdict(.warn, "the join took \(Int(joinSeconds)) s (it includes your time on the prompt)") }
            await fetchPhoto(context, shot: shot, ssid: ssid, opened: opened)
        } else if attempts.last?["result"] as? String == "\(WifiJoinResult.userDenied)" {
            report.verdict(.inconclusive, "the prompt was declined")
        } else {
            report.verdict(.fail, "iOS could not join the access point: \(attempts)")
        }

        // 4. Close the session without deleting anything, leave the network, and watch the way back.
        context.progress("Closing the session (non-destructive) and leaving the network…")
        _ = await env.ble.send(E09.Command.fileDownloadFinish, payload: [E09.Param.downloadFinish, E09.Param.downloadNotClear])
        let leaveStarted = ProcessInfo.processInfo.systemUptime
        env.wifi.leave(ssid: ssid)
        var restoredSeconds: Double?
        while ProcessInfo.processInfo.systemUptime - leaveStarted < 60, !context.isCancelled {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            let now = await env.wifi.currentSSID()
            if let previousSSID, now == previousSSID { restoredSeconds = ProcessInfo.processInfo.systemUptime - leaveStarted; break }
            if previousSSID == nil, env.network.current?.interfaces.contains("wifi") == true, now != ssid {
                restoredSeconds = ProcessInfo.processInfo.systemUptime - leaveStarted
                break
            }
        }
        report.set("previousWifiRestoredSeconds", restoredSeconds)
        report.set("networkTimeline", env.network.timeline(since: started))
        if restoredSeconds == nil { report.verdict(.warn, "the previous Wi-Fi was not back within 60 s of leaving the access point") }
        if !report.hasVerdicts { report.verdict(.pass, "joined, listed, identified and downloaded the photo within budget") }
    }

    /// Steps 4–6: wait for the HTTP server, identify the stored photo, download it.
    @MainActor
    private static func fetchPhoto(_ context: ExperimentContext, shot: StoredShot, ssid: String, opened: TimeInterval) async {
        let report = context.report
        let env = context.environment
        context.progress("Waiting for the glasses' HTTP server…")
        guard let server = await env.wifi.waitForServer(timeout: 45) else {
            report.verdict(.fail, "joined, but http://192.168.169.1/app/getfilelist never answered within 45 s (Local Network permission denied? iOS dropped the no-internet network?)")
            return
        }
        report.set("httpReadyAfterJoinSeconds", server.readySeconds)
        report.set("httpReadyAfterOpenSeconds", ProcessInfo.processInfo.systemUptime - opened)
        report.set("fileListRequestSeconds", server.requestSeconds)
        report.set("fileCount", server.files.count)

        // Identification: the newest JPEG by name should be the photo just stored, stamped within seconds of the trigger.
        let newest = server.files.filter(\.isJPEG).sorted { $0.name < $1.name }.last
        guard let newest else {
            report.verdict(.inconclusive, "the file list contains no JPEG")
            return
        }
        report.set("newestFile", newest.name)
        if let date = newest.dateFromName() {
            let delta = date.timeIntervalSince(shot.triggeredAt)
            report.set("newestFileMinusTriggerSeconds", delta)
            if delta >= -5 && delta <= 20 {
                report.note(String(format: "the newest file is stamped %+.1f s from the trigger: it is the photo just stored", delta))
            } else {
                report.verdict(.warn, "the newest file is stamped \(Int(delta)) s from the trigger: probably NOT the photo just stored")
            }
        } else {
            report.note("the newest file name carries no parsable date")
        }

        var seconds: [Double] = [], speeds: [Double] = []
        var lastData: Data?
        for round in 1...Int(context.value("downloadRounds")) {
            if context.isCancelled { return }
            context.progress("Download \(round)…")
            if let result = await env.wifi.download(newest) {
                seconds.append(result.seconds)
                speeds.append(Double(result.data.count) / 1024 / result.seconds)
                lastData = result.data
            }
        }
        report.set("downloadSeconds", Stats.summary(seconds))
        report.set("downloadKBps", Stats.summary(speeds))
        if let data = lastData {
            report.set("downloadedBytes", data.count)
            if let size = JPEG.dimensions(data) { report.set("downloadedResolution", "\(size.width)x\(size.height)") }
            report.set("downloadedJPEGTerminated", JPEG.isTerminated(data))
            ReportStore.saveMedia(data, name: "wifi_\(newest.name.replacingOccurrences(of: "/", with: "_"))")
        } else {
            report.verdict(.fail, "no download succeeded")
        }
        let cold = ProcessInfo.processInfo.systemUptime - opened
        report.set("openToDownloadedSeconds", cold)
        if cold > 20 { report.verdict(.warn, "open → downloaded took \(Int(cold)) s: too slow for an interactive 'what am I looking at?'") }
    }
}
