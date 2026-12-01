import Foundation

// MARK: - Repair of a re-sent block

/// A photo rebuilt without the block that the glasses sent twice.
public struct RepairedPhoto: Equatable {
    /// The repaired image bytes (length equals the announced size).
    public let data: Data
    /// Estimated number of chunks removed: `excess / size of the first chunk`, at least 1.
    public let removedChunks: Int
}

/// Removes the duplicated block that the E09 firmware sometimes inserts into a BLE photo.
///
/// ## The defect
/// On the tested unit, about one BLE capture in five (10 of 54 compared captures) arrived exactly **500 bytes
/// longer than the size announced in `PHOTO_START`**. In saved examples, two consecutive 500-byte blocks are
/// byte-identical (about 208 distinct byte values each, so they are image data, not padding): the firmware
/// re-sent a block and kept advancing its offset counter, shifting everything after it. The duplicate was the
/// first block in one capture and a later block in others. Without repair the image shows a band of noise and a
/// displaced picture.
///
/// ## Why the algorithm ignores chunk boundaries and offsets
/// The real chunk size is unknown (500 is the size of the duplicated *block*, not necessarily of a chunk), and
/// two earlier versions failed on real data: one looked for "a chunk equal to the previous chunk", the other
/// required the declared offsets to be contiguous. Both silently did nothing. This version therefore works on
/// the concatenated payloads in arrival order:
///
/// 1. `excess = received − announced`. If it is not positive, nothing is done (identical neighbouring blocks are
///    then legitimate image data, for example a flat area).
/// 2. Look for a block of exactly `excess` bytes that is **immediately repeated**.
/// 3. Drop one copy; the result then has the announced size by construction.
/// 4. Accept it only if `validate` approves (by default: a properly terminated JPEG) **and** the repair is
///    unambiguous: if several different repairs would pass validation (a flat region that also repeats), the
///    function refuses rather than guess and risk deleting genuine data.
///
/// The repair was verified on saved real captures for assumed chunk sizes of 500, 496, 250, 244, 100 and 20
/// bytes, and live on the glasses (it triggered twice in 15 captures and restored the announced size exactly).
public enum PhotoRepair {

    /// - Parameters:
    ///   - chunks: the received chunks in arrival order. Only payloads and their order are used; the declared
    ///     offsets are accepted for API symmetry but deliberately ignored.
    ///   - announcedSize: total size announced in `PHOTO_START`.
    ///   - validate: final check on the rebuilt bytes.
    /// - Returns: the repaired photo, or `nil` when no safe repair exists (no excess, no repeated block of that
    ///   length, ambiguity, or a failed validation). `nil` means "leave the data as received".
    public static func rebuild(
        chunks: [(offset: Int, data: [UInt8])],
        announcedSize: Int,
        validate: (Data) -> Bool = JPEG.isTerminated
    ) -> RepairedPhoto? {
        let stream = chunks.flatMap { $0.data }
        let excess = stream.count - announcedSize
        guard excess > 0, excess * 2 <= stream.count else { return nil }

        var repairs = Set<Data>()
        var position = 0
        while position + 2 * excess <= stream.count {
            // `elementsEqual` stops at the first difference, so the scan is cheap on real image data
            // (about 60 ms in a debug build for a 17 KB image).
            if stream[position..<position + excess].elementsEqual(stream[position + excess..<position + 2 * excess]) {
                var rebuilt = Data(capacity: announcedSize)
                rebuilt.append(contentsOf: stream[0..<position])
                rebuilt.append(contentsOf: stream[(position + excess)...])      // drop the first copy
                if rebuilt.count == announcedSize, validate(rebuilt) { repairs.insert(rebuilt) }
            }
            position += 1
        }
        // Several positions can yield the SAME bytes (a run of identical data): that is not an ambiguity.
        guard repairs.count == 1, let repaired = repairs.first else { return nil }
        let typicalChunk = max(1, chunks.first?.data.count ?? excess)
        return RepairedPhoto(data: repaired, removedChunks: max(1, excess / typicalChunk))
    }
}
