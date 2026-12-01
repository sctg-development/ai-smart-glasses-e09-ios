import Foundation

// MARK: - BLE photo reassembly

/// The outcome of one complete BLE photo transfer.
public struct ReceivedPhoto: Equatable {
    /// The image as the app should use it (repaired if a re-sent block was detected).
    public let data: Data
    /// Size announced in `PHOTO_START`, if the start frame carried one.
    public let announcedSize: Int?
    /// Number of bytes received before any repair.
    public let rawByteCount: Int
    /// Whether a re-sent block was detected and removed (see ``PhotoRepair``).
    public let repaired: Bool
    /// Number of `PHOTO_TRANS` chunks received.
    public let chunkCount: Int
    /// Whether the highest byte actually written stayed below the announced size, i.e. a chunk was probably lost.
    public let possiblyTruncated: Bool
    /// Whether the final bytes form a properly terminated JPEG.
    public let jpegTerminated: Bool
    /// Pixel size read from the JPEG header, if present.
    public let dimensions: (width: Int, height: Int)?

    public static func == (lhs: ReceivedPhoto, rhs: ReceivedPhoto) -> Bool {
        lhs.data == rhs.data && lhs.announcedSize == rhs.announcedSize && lhs.rawByteCount == rhs.rawByteCount
            && lhs.repaired == rhs.repaired && lhs.chunkCount == rhs.chunkCount
            && lhs.possiblyTruncated == rhs.possiblyTruncated && lhs.jpegTerminated == rhs.jpegTerminated
    }
}

/// What a file-channel frame meant for the reassembler.
public enum PhotoReassemblerEvent: Equatable {
    /// `PHOTO_START` was received; the associated value is the announced size, if present.
    case started(announcedSize: Int?)
    /// A `PHOTO_TRANS` chunk was stored.
    case chunk(offset: Int, length: Int)
    /// `PHOTO_END` was received; the transfer is complete.
    case finished(ReceivedPhoto)
    /// The frame was not a photo frame, or was too short to use.
    case ignored
}

/// State machine that rebuilds a JPEG from the `AA15` file-channel frames of a BLE photo transfer.
///
/// Frame formats (payloads, after ``FrameCodec/parseFile(_:)``):
/// * `PHOTO_START` (`0x97`): bytes 2–3 hold the total JPEG size, big-endian (confirmed on hardware).
/// * `PHOTO_TRANS` (`0x98`): bytes 0–3 are a big-endian byte offset, the rest is image data.
/// * `PHOTO_END` (`0x99`): no useful payload.
///
/// Chunks are written at their declared offset (so a chunk delivered twice at the same offset is idempotent),
/// and the payloads are also kept in arrival order so that ``PhotoRepair`` can remove a block that the glasses
/// re-sent with a shifted offset. The reassembler never talks to Bluetooth: feed it frames, read events.
public struct PhotoReassembler {

    /// Size announced by the last `PHOTO_START`.
    public private(set) var announcedSize: Int?

    private var buffer = Data()
    private var chunks: [(offset: Int, data: [UInt8])] = []
    private var highWaterMark = 0

    public init() {}

    /// Forgets any transfer in progress.
    public mutating func reset() {
        announcedSize = nil
        buffer = Data()
        chunks = []
        highWaterMark = 0
    }

    /// Consumes one file-channel frame.
    ///
    /// - Parameter frame: a frame from ``FrameCodec/parseFile(_:)``.
    /// - Returns: what the frame meant; ``PhotoReassemblerEvent/finished(_:)`` carries the finished image.
    public mutating func handle(_ frame: FileFrame) -> PhotoReassemblerEvent {
        switch frame.command {
        case E09.Command.photoStart:
            reset()
            if frame.payload.count >= 4 {
                announcedSize = (Int(frame.payload[2]) << 8) | Int(frame.payload[3])
            }
            // Pre-size the buffer so chunks can be written at their declared offset, in any order.
            buffer = Data(count: announcedSize ?? 0)
            return .started(announcedSize: announcedSize)

        case E09.Command.photoTransfer:
            guard frame.payload.count > 4 else { return .ignored }
            // Four big-endian bytes, combined step by step (one long expression is too slow to type-check).
            var offset = 0
            for index in 0..<4 { offset = (offset << 8) | Int(frame.payload[index]) }
            let bytes = Array(frame.payload[4...])
            let end = offset + bytes.count
            // A hostile or corrupt offset must not make us allocate gigabytes: the largest image seen is ~20 KB.
            guard end <= 8_000_000 else { return .ignored }
            if buffer.count < end { buffer.append(contentsOf: repeatElement(0, count: end - buffer.count)) }
            buffer.replaceSubrange(offset..<end, with: bytes)
            highWaterMark = max(highWaterMark, end)
            chunks.append((offset, bytes))
            return .chunk(offset: offset, length: bytes.count)

        case E09.Command.photoEnd:
            return .finished(finish())

        default:
            return .ignored
        }
    }

    /// Builds the final result, applying the repair when the received size exceeds the announced one.
    private func finish() -> ReceivedPhoto {
        var final = buffer
        var repaired = false
        if let announced = announcedSize, buffer.count > announced,
           let fix = PhotoRepair.rebuild(chunks: chunks, announcedSize: announced) {
            final = fix.data
            repaired = true
        }
        let truncated = announcedSize.map { highWaterMark < $0 } ?? false
        return ReceivedPhoto(
            data: final, announcedSize: announcedSize, rawByteCount: buffer.count, repaired: repaired,
            chunkCount: chunks.count, possiblyTruncated: truncated,
            jpegTerminated: JPEG.isTerminated(final), dimensions: JPEG.dimensions(final))
    }

    /// Per-chunk trace (index, declared offset, length, first four bytes) for diagnosing a transfer whose size
    /// still differs from the announced one after the repair attempt.
    public func chunkTrace() -> String {
        chunks.enumerated().map { index, chunk in
            let head = chunk.data.prefix(4).map { String(format: "%02x", $0) }.joined()
            return "\(index) offset=\(chunk.offset) length=\(chunk.data.count) head=\(head)"
        }.joined(separator: "\n")
    }
}
