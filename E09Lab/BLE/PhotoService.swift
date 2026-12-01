import E09Core
import Foundation

// MARK: - Photo capture over BLE

/// Result of a `TAKE_PHOTO` with the **preview** style (`0x31`).
struct PreviewCapture {
    /// The received image, or `nil` if the transfer did not complete before the timeout.
    var photo: ReceivedPhoto?
    /// Seconds from the write to the `TAKE_PHOTO` acknowledgement.
    var ackSeconds: Double?
    /// Seconds from the write to `PHOTO_START` (the glasses' own capture time, about 2.2 s on the tested unit).
    var firstChunkSeconds: Double?
    /// Seconds from the write to `PHOTO_END` (about 2.7–3.2 s on the tested unit).
    var totalSeconds: Double?
    /// Chunk-by-chunk trace, filled when the received size still differs from the announced one.
    var chunkTrace: String?
}

/// Result of a `TAKE_PHOTO` with the **stored** style (`0x30`).
struct StoredShot {
    /// Wall-clock time at which the command was sent. A stored photo's file name carries the glasses' clock, which
    /// should match this to within a second or so (verified: +0.16 s on the tested unit).
    var triggeredAt = Date()
    var ackSeconds: Double?
    /// Seconds until the glasses pushed the thumbnail count, i.e. until the new file existed (2.45 s measured).
    var countPushSeconds: Double?
    /// Raw payload of that push (`0007` after `0006` on the tested unit).
    var countPushHex: String?
    /// Frames seen on the file channel: **0 expected**, the stored style sends no BLE preview.
    var previewFrames = 0
}

/// The two ways of taking a photo, built on ``BLEManager``.
///
/// Verified on hardware (one unit): `TAKE_PHOTO` with parameter `0x31` returns a 320×180 preview over BLE and
/// stores nothing; with `0x30` it stores a photo exactly like the physical button and announces it with a
/// thumbnail-count push, without any BLE preview. The official app uses `0x30` for its own photo button and voice
/// command, and `0x31` for AI photo recognition.
@MainActor
final class PhotoService {
    private let ble: BLEManager
    private let log: LabLog

    init(ble: BLEManager, log: LabLog) {
        self.ble = ble
        self.log = log
    }

    /// Mutable state shared with the notification observer (a reference type because the closure outlives the call).
    private final class Capture {
        var reassembler = PhotoReassembler()
        var photo: ReceivedPhoto?
        var ack: TimeInterval?
        var start: TimeInterval?
        var end: TimeInterval?
        var countPush: TimeInterval?
        var countPushHex: String?
        var previewFrames = 0
    }

    /// Takes a preview photo (`0x31`) and rebuilds it, repairing a re-sent block if the firmware produced one.
    ///
    /// - Parameter timeout: seconds to wait for `PHOTO_END`.
    func takePreview(timeout: TimeInterval = 20) async -> PreviewCapture {
        let capture = Capture()
        let token = ble.addObserver { notification in
            switch notification {
            case .command(let frame, let uptime) where frame.command == E09.Command.takePhoto:
                if capture.ack == nil { capture.ack = uptime }
            case .file(let frame, let uptime):
                switch capture.reassembler.handle(frame) {
                case .started: capture.start = uptime
                case .finished(let photo):
                    capture.photo = photo
                    capture.end = uptime
                default: break
                }
            default: break
            }
        }
        defer { ble.removeObserver(token) }

        let wrote = ProcessInfo.processInfo.systemUptime
        _ = await ble.send(E09.Command.takePhoto, payload: [E09.Param.takePhotoHighQuality])
        while capture.photo == nil, ProcessInfo.processInfo.systemUptime - wrote < timeout {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }

        var result = PreviewCapture()
        result.photo = capture.photo
        result.ackSeconds = capture.ack.map { $0 - wrote }
        result.firstChunkSeconds = capture.start.map { $0 - wrote }
        result.totalSeconds = capture.end.map { $0 - wrote }
        if let photo = capture.photo, let announced = photo.announcedSize, photo.data.count != announced {
            result.chunkTrace = capture.reassembler.chunkTrace()
            log.warn("photo", "size still differs from the announced one after repair (\(photo.data.count) vs \(announced))")
        }
        return result
    }

    /// Takes a stored photo (`0x30`), exactly like pressing the physical button once.
    ///
    /// - Parameter timeout: seconds to wait for the thumbnail-count push.
    func takeStoredPhoto(timeout: TimeInterval = 10) async -> StoredShot {
        let capture = Capture()
        let token = ble.addObserver { notification in
            switch notification {
            case .command(let frame, let uptime):
                if frame.command == E09.Command.takePhoto, capture.ack == nil { capture.ack = uptime }
                if frame.command == E09.Command.receiveThumbnailCount, capture.countPush == nil {
                    capture.countPush = uptime
                    capture.countPushHex = ThumbnailCount.hex(frame.payload)
                }
            case .file:
                capture.previewFrames += 1
            default: break
            }
        }
        defer { ble.removeObserver(token) }

        var shot = StoredShot()
        let wrote = ProcessInfo.processInfo.systemUptime
        shot.triggeredAt = Date()
        _ = await ble.send(E09.Command.takePhoto, payload: [E09.Param.takePhotoThumbnail])
        while capture.countPush == nil, ProcessInfo.processInfo.systemUptime - wrote < timeout {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        try? await Task.sleep(nanoseconds: 500_000_000)               // let trailing frames arrive
        shot.ackSeconds = capture.ack.map { $0 - wrote }
        shot.countPushSeconds = capture.countPush.map { $0 - wrote }
        shot.countPushHex = capture.countPushHex
        shot.previewFrames = capture.previewFrames
        return shot
    }

    /// Reads the number of stored items as the glasses report it (raw payload hex).
    func thumbnailCountHex() async -> String? {
        guard let answer = await ble.request(E09.Command.pullThumbnailCount, payload: [E09.Param.none],
                                             expect: E09.Command.receiveThumbnailCount, timeout: 3) else { return nil }
        return ThumbnailCount.hex(answer.payload)
    }
}
