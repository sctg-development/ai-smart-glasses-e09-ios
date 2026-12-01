import E09Core
import Foundation

// MARK: - E3 — Photos over BLE (both styles)

/// Takes photos with both `TAKE_PHOTO` styles and measures what each does.
///
/// ## Questions it answers
/// * How long does the BLE preview (`0x31`) take over the iOS Bluetooth stack (2.7–3.2 s on a Mac), and does the
///   firmware's re-sent block (about one capture in five) also occur — and get repaired — on an iPhone?
/// * Does the stored style (`0x30`) behave the same way on iOS: acknowledgement within ~35 ms, a thumbnail-count push
///   after ~2.4 s, no BLE preview, and the stored-item count going up by one?
///
/// ## Side effects on the glasses
/// Each iteration stores **one photo** (the `0x30` shot). Nothing is ever deleted. Previews are saved on the phone in
/// `Documents/e09lab_media` (visible in the Files app and in the Media screen) so a repaired image can be checked by eye.
enum PhotoExperiment {

    static let spec = ExperimentSpec(
        id: "photo",
        title: "E3 · BLE photos (0x31 preview, 0x30 stored)",
        summary: "Preview timing and integrity (re-sent block repair) and the stored-photo signature, over the iOS stack.",
        instructions: "Point the glasses at something recognisable. Each iteration stores one photo on the glasses; nothing is deleted. Previews are saved on the phone.",
        parameters: [
            ExperimentParameter(key: "iterations", label: "Iterations", unit: "", defaultValue: 5, range: 1...20, step: 1),
        ],
        body: run)

    @MainActor
    static func run(_ context: ExperimentContext) async {
        let report = context.report
        let env = context.environment
        guard context.requireConnection() else { return }
        let iterations = Int(context.value("iterations"))

        var totals: [Double] = [], firstChunk: [Double] = [], acks: [Double] = []
        var failures = 0, repairedCount = 0, mismatches = 0, truncated = 0
        var sizes = Set<String>()
        var storedAck: [Double] = [], storedPush: [Double] = []
        var countTransitions: [[String: Any]] = []
        var storedPreviewFrames = 0, storedCountIncreased = 0

        for index in 1...iterations {
            if context.isCancelled { break }

            // --- 0x31: the BLE preview -------------------------------------------------------------------
            context.progress("Iteration \(index)/\(iterations): preview (0x31)…")
            let preview = await env.photos.takePreview()
            if let photo = preview.photo, let total = preview.totalSeconds {
                totals.append(total)
                if let first = preview.firstChunkSeconds { firstChunk.append(first) }
                if let ack = preview.ackSeconds { acks.append(ack) }
                if let size = photo.dimensions { sizes.insert("\(size.width)x\(size.height)") }
                if photo.repaired {
                    repairedCount += 1
                    report.note("capture \(index): the glasses re-sent a block (\(photo.rawByteCount) → \(photo.data.count) bytes); repaired")
                }
                if let announced = photo.announcedSize, photo.data.count != announced {
                    mismatches += 1
                    report.note("capture \(index): size \(photo.data.count) still differs from announced \(announced) after repair")
                    if let trace = preview.chunkTrace {
                        ReportStore.saveMedia(Data(trace.utf8), name: "chunk_trace_\(index).txt")
                    }
                }
                if photo.possiblyTruncated { truncated += 1 }
                let name = "preview_\(index)\(photo.repaired ? "_repaired" : "").jpg"
                ReportStore.saveMedia(photo.data, name: name)
                context.progress(String(format: "  preview %d bytes in %.2f s%@", photo.data.count, total, photo.repaired ? " (repaired)" : ""))
            } else {
                failures += 1
                context.progress("  preview failed (no PHOTO_END before the timeout)")
            }
            try? await Task.sleep(nanoseconds: 1_500_000_000)

            // --- 0x30: a stored photo ---------------------------------------------------------------------
            context.progress("Iteration \(index)/\(iterations): stored photo (0x30)…")
            let before = await env.photos.thumbnailCountHex()
            let shot = await env.photos.takeStoredPhoto()
            let after = await env.photos.thumbnailCountHex()
            if let ack = shot.ackSeconds { storedAck.append(ack) }
            if let push = shot.countPushSeconds { storedPush.append(push) }
            storedPreviewFrames += shot.previewFrames
            if let before, let after, let b = ThumbnailCount.decode(bytes(before)), let a = ThumbnailCount.decode(bytes(after)), a == b + 1 {
                storedCountIncreased += 1
            }
            countTransitions.append(["iteration": index, "before": before as Any, "afterShot": after as Any, "pushPayload": shot.countPushHex as Any])
            context.progress("  ack \(shot.ackSeconds.map { String(format: "%.0f ms", $0 * 1000) } ?? "none"), count push \(shot.countPushSeconds.map { String(format: "%.2f s", $0) } ?? "none"), count \(before ?? "?") → \(after ?? "?")")
            try? await Task.sleep(nanoseconds: 1_500_000_000)
        }

        report.set("iterations", iterations)
        report.set("previewFailures", failures)
        report.set("previewTotalSeconds", Stats.summary(totals))
        report.set("previewFirstChunkSeconds", Stats.summary(firstChunk))
        report.set("previewAckSeconds", Stats.summary(acks))
        report.set("previewResolutions", Array(sizes))
        report.set("capturesWithResentBlock", repairedCount)
        report.set("capturesStillMismatched", mismatches)
        report.set("capturesPossiblyTruncated", truncated)
        report.set("storedAckSeconds", Stats.summary(storedAck))
        report.set("storedCountPushSeconds", Stats.summary(storedPush))
        report.set("storedPreviewFramesTotal", storedPreviewFrames)
        report.set("storedCountIncreasedByOne", "\(storedCountIncreased)/\(iterations)")
        report.set("thumbnailCounts", countTransitions)

        if failures == iterations { report.verdict(.fail, "all \(iterations) previews failed") } else {
            if failures > 0 { report.verdict(.warn, "\(failures)/\(iterations) previews failed") }
            if repairedCount > 0 { report.verdict(.warn, "\(repairedCount)/\(iterations) previews contained a re-sent block (repaired by the app; a client MUST do the same)") }
            if mismatches > 0 { report.verdict(.fail, "\(mismatches) preview(s) still had the wrong size after repair: see the chunk trace files in the Media screen") }
            if sizes.contains(where: { $0.hasPrefix("320x") }) { report.verdict(.warn, "the BLE preview is 320×180: a thumbnail, small for vision models") }
        }
        if storedPreviewFrames > 0 { report.verdict(.warn, "the stored style (0x30) sent \(storedPreviewFrames) BLE preview frame(s): unexpected, 0 were seen on a Mac") }
        if storedPush.count < iterations { report.verdict(.warn, "the thumbnail-count push was missing after \(iterations - storedPush.count) stored shot(s)") }
        if !report.hasVerdicts { report.verdict(.pass, "previews complete and clean, stored shots announced by a count push") }
    }

    /// Parses a hex string such as `"0007"` back to bytes.
    private static func bytes(_ hex: String) -> [UInt8] {
        stride(from: 0, to: hex.count - 1, by: 2).compactMap { UInt8(hex.dropFirst($0).prefix(2), radix: 16) }
    }
}
