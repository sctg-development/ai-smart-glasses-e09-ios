import XCTest
@testable import E09Core

/// Tests of the BLE photo pipeline: JPEG inspection, the repair of the block the firmware re-sends, and the
/// frame-level reassembler. The repair cases mirror what was observed on real captures (see ``PhotoRepair``).
final class PhotoTests: XCTestCase {

    // MARK: Helpers

    /// Splits `bytes` into chunks of `size`, with cumulative declared offsets like `PHOTO_TRANS` frames.
    private func chunked(_ bytes: [UInt8], size: Int = 500) -> [(offset: Int, data: [UInt8])] {
        var result: [(offset: Int, data: [UInt8])] = []
        var offset = 0
        while offset < bytes.count {
            let end = min(offset + size, bytes.count)
            result.append((offset, Array(bytes[offset..<end])))
            offset = end
        }
        return result
    }

    /// Deterministic pseudo-random bytes (so no two 500-byte blocks are accidentally equal). With `jpeg: true`
    /// the data starts with the SOI marker and ends with EOI, like a real capture.
    private func sampleImage(count: Int, jpeg: Bool = true) -> [UInt8] {
        var state: UInt32 = 12345
        var bytes = (0..<count).map { _ -> UInt8 in
            state = state &* 1_664_525 &+ 1_013_904_223
            return UInt8(truncatingIfNeeded: state >> 16)
        }
        if jpeg, count >= 4 { bytes[0] = 0xFF; bytes[1] = 0xD8; bytes[count - 2] = 0xFF; bytes[count - 1] = 0xD9 }
        return bytes
    }

    /// Wraps a payload in a file-channel frame (the footer and checksum are not inspected by the parser).
    private func fileFrame(_ command: UInt8, _ payload: [UInt8]) -> FileFrame {
        FileFrame(command: command, payload: payload)
    }

    private func startFrame(announced: Int) -> FileFrame {
        fileFrame(E09.Command.photoStart, [0x00, 0x00, UInt8(announced >> 8), UInt8(announced & 0xFF)])
    }

    private func transFrame(offset: Int, _ data: [UInt8]) -> FileFrame {
        let header = [UInt8((offset >> 24) & 0xFF), UInt8((offset >> 16) & 0xFF), UInt8((offset >> 8) & 0xFF), UInt8(offset & 0xFF)]
        return fileFrame(E09.Command.photoTransfer, header + data)
    }

    // MARK: JPEG

    func testJPEGTerminatedAcceptsZeroPaddingLikeTheGlassesSample() {
        // The real preview ends "... FF D9 00 00 00".
        XCTAssertTrue(JPEG.isTerminated(Data([0xFF, 0xD8, 0x11, 0x22, 0x33, 0xFF, 0xD9, 0x00, 0x00, 0x00])))
    }

    func testJPEGTerminatedRejectsTruncatedAndNonJPEG() {
        XCTAssertFalse(JPEG.isTerminated(Data([0xFF, 0xD8, 0x11, 0x22, 0x33, 0x44])))
        XCTAssertFalse(JPEG.isTerminated(Data([0x00, 0x01, 0xFF, 0xD9])))
        XCTAssertFalse(JPEG.isTerminated(Data()))
    }

    func testJPEGDimensionsFromAFrameHeader() {
        // SOI, APP0 (length 4), SOF0 for 320x180, EOI.
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x04, 0x00, 0x00,
                         0xFF, 0xC0, 0x00, 0x11, 0x08, 0x00, 0xB4, 0x01, 0x40, 0x03, 0x01, 0x22, 0x00, 0x02, 0x11, 0x01, 0x03, 0x11, 0x01,
                         0xFF, 0xD9])
        let size = JPEG.dimensions(jpeg)
        XCTAssertEqual(size?.width, 320)
        XCTAssertEqual(size?.height, 180)
        XCTAssertNil(JPEG.dimensions(Data([0x00, 0x01, 0x02, 0x03, 0x04, 0x05])))
    }

    // MARK: Repair

    func testResentChunkIsRemovedAndTheAnnouncedSizeRestored() throws {
        let original = sampleImage(count: 11_404)                 // size of a real corrupted capture
        let source = chunked(original)
        var shifted: [(offset: Int, data: [UInt8])] = []
        var offset = 0
        for (index, chunk) in source.enumerated() {
            shifted.append((offset, chunk.data)); offset += chunk.data.count
            if index == 7 { shifted.append((offset, chunk.data)); offset += chunk.data.count }   // chunk 7 sent twice
        }
        XCTAssertEqual(offset, 11_404 + 500)
        let repaired = try XCTUnwrap(PhotoRepair.rebuild(chunks: shifted, announcedSize: 11_404))
        XCTAssertEqual(repaired.removedChunks, 1)
        XCTAssertEqual(Array(repaired.data), original, "the image must be byte-identical to the original")
    }

    func testTheFirstChunkMayBeTheDuplicateAndOffsetsAreIgnored() throws {
        let original = sampleImage(count: 3_000)
        var chunks = chunked(original)
        chunks.insert(chunks[0], at: 1)
        for index in chunks.indices { chunks[index].offset = index * 7 }      // arbitrary, non-contiguous offsets
        let repaired = try XCTUnwrap(PhotoRepair.rebuild(chunks: chunks, announcedSize: 3_000))
        XCTAssertEqual(Array(repaired.data), original)
    }

    func testResentWindowOfSeveralSmallChunksIsRemoved() throws {
        let original = sampleImage(count: 6_000)
        let chunks = chunked(original, size: 250)
        var resent: [(offset: Int, data: [UInt8])] = []
        for (index, chunk) in chunks.enumerated() {
            resent.append(chunk)
            if index == 9 { resent.append(chunks[8]); resent.append(chunks[9]) }   // window 8-9 sent twice
        }
        let repaired = try XCTUnwrap(PhotoRepair.rebuild(chunks: resent, announcedSize: 6_000))
        XCTAssertEqual(Array(repaired.data), original)
        XCTAssertEqual(repaired.removedChunks, 2)
    }

    func testDuplicateThatDoesNotStartOnAChunkBoundaryIsRemoved() throws {
        let original = sampleImage(count: 5_000)
        var stream = original
        stream.insert(contentsOf: original[1_234..<1_734], at: 1_734)
        let repaired = try XCTUnwrap(PhotoRepair.rebuild(chunks: chunked(stream, size: 496), announcedSize: 5_000))
        XCTAssertEqual(Array(repaired.data), original)
    }

    func testNoExcessMeansNoChangeEvenWithIdenticalNeighbours() {
        // A flat image area legitimately produces identical consecutive blocks: leave it alone.
        var bytes = sampleImage(count: 1_000)
        bytes.append(contentsOf: Array(repeating: 0x55, count: 1_000))
        XCTAssertNil(PhotoRepair.rebuild(chunks: chunked(bytes), announcedSize: bytes.count))
    }

    func testRepairRefusesWhenTheResultIsNotAValidJPEG() {
        var chunks = chunked(sampleImage(count: 3_000, jpeg: false))
        chunks.insert(chunks[2], at: 3)
        XCTAssertNil(PhotoRepair.rebuild(chunks: chunks, announcedSize: 3_000))
    }

    func testRepairRefusesWhenNoRepeatedBlockMatchesTheExcess() {
        var bytes = sampleImage(count: 2_000)
        bytes.append(contentsOf: sampleImage(count: 123))
        XCTAssertNil(PhotoRepair.rebuild(chunks: chunked(bytes), announcedSize: 2_000))
    }

    func testRepairRefusesWhenSeveralDifferentRepairsWouldPass() {
        // A flat region also repeats in blocks of 500: removing one of its blocks is a different, equally
        // "valid" repair from removing the true duplicate, so the function must not guess.
        var original = sampleImage(count: 500)
        original.append(contentsOf: Array(repeating: 0x7F, count: 1_500))
        original.append(contentsOf: sampleImage(count: 1_500, jpeg: false).dropLast(2) + [0xFF, 0xD9])
        var stream = original
        stream.insert(contentsOf: Array(original[2_500..<3_000]), at: 3_000)       // genuine resend of the tail block
        XCTAssertNil(PhotoRepair.rebuild(chunks: chunked(stream), announcedSize: original.count))
    }

    func testRepairIsFastOnARealisticSizedImage() throws {
        let original = sampleImage(count: 30_000)
        var stream = original
        stream.insert(contentsOf: original[14_000..<14_500], at: 14_500)
        let start = Date()
        let repaired = try XCTUnwrap(PhotoRepair.rebuild(chunks: chunked(stream), announcedSize: 30_000))
        XCTAssertEqual(Array(repaired.data), original)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.0, "it runs on the Bluetooth delegate queue: it must stay quick")
    }

    // MARK: Reassembler

    func testReassemblerBuildsACleanTransfer() throws {
        let image = sampleImage(count: 2_300)
        var reassembler = PhotoReassembler()
        XCTAssertEqual(reassembler.handle(startFrame(announced: image.count)), .started(announcedSize: image.count))
        var result: ReceivedPhoto?
        for chunk in chunked(image) {
            XCTAssertEqual(reassembler.handle(transFrame(offset: chunk.offset, chunk.data)), .chunk(offset: chunk.offset, length: chunk.data.count))
        }
        if case .finished(let photo) = reassembler.handle(fileFrame(E09.Command.photoEnd, [])) { result = photo }
        let photo = try XCTUnwrap(result)
        XCTAssertEqual(Array(photo.data), image)
        XCTAssertFalse(photo.repaired)
        XCTAssertFalse(photo.possiblyTruncated)
        XCTAssertTrue(photo.jpegTerminated)
        XCTAssertEqual(photo.chunkCount, 5)
    }

    func testReassemblerRepairsAShiftedResend() throws {
        let image = sampleImage(count: 2_300)
        var reassembler = PhotoReassembler()
        _ = reassembler.handle(startFrame(announced: image.count))
        var offset = 0
        for (index, chunk) in chunked(image).enumerated() {
            _ = reassembler.handle(transFrame(offset: offset, chunk.data)); offset += chunk.data.count
            if index == 1 { _ = reassembler.handle(transFrame(offset: offset, chunk.data)); offset += chunk.data.count }
        }
        guard case .finished(let photo) = reassembler.handle(fileFrame(E09.Command.photoEnd, [])) else { return XCTFail("no result") }
        XCTAssertTrue(photo.repaired)
        XCTAssertEqual(photo.rawByteCount, image.count + 500)
        XCTAssertEqual(Array(photo.data), image)
    }

    func testChunkDeliveredTwiceAtTheSameOffsetIsHarmless() throws {
        let image = sampleImage(count: 1_200)
        var reassembler = PhotoReassembler()
        _ = reassembler.handle(startFrame(announced: image.count))
        for chunk in chunked(image) {
            _ = reassembler.handle(transFrame(offset: chunk.offset, chunk.data))
            _ = reassembler.handle(transFrame(offset: chunk.offset, chunk.data))      // delivered twice, same offset
        }
        guard case .finished(let photo) = reassembler.handle(fileFrame(E09.Command.photoEnd, [])) else { return XCTFail("no result") }
        XCTAssertEqual(Array(photo.data), image, "writing at the declared offset is idempotent")
    }

    func testMissingChunkIsReportedAsPossiblyTruncated() throws {
        let image = sampleImage(count: 1_500)
        var reassembler = PhotoReassembler()
        _ = reassembler.handle(startFrame(announced: image.count))
        let chunks = chunked(image)
        _ = reassembler.handle(transFrame(offset: chunks[0].offset, chunks[0].data))
        _ = reassembler.handle(transFrame(offset: chunks[1].offset, chunks[1].data))      // last chunk lost
        guard case .finished(let photo) = reassembler.handle(fileFrame(E09.Command.photoEnd, [])) else { return XCTFail("no result") }
        XCTAssertTrue(photo.possiblyTruncated)
        XCTAssertFalse(photo.jpegTerminated)
    }

    func testReassemblerIgnoresUnrelatedAndHostileFrames() {
        var reassembler = PhotoReassembler()
        XCTAssertEqual(reassembler.handle(fileFrame(0x42, [1, 2, 3])), .ignored)
        XCTAssertEqual(reassembler.handle(fileFrame(E09.Command.photoTransfer, [0, 0, 0])), .ignored)              // too short
        XCTAssertEqual(reassembler.handle(transFrame(offset: 0x7FFF_0000, [1, 2, 3])), .ignored)                  // absurd offset
    }

    func testChunkTraceListsEveryChunk() {
        var reassembler = PhotoReassembler()
        _ = reassembler.handle(startFrame(announced: 600))
        _ = reassembler.handle(transFrame(offset: 0, [0xFF, 0xD8, 0x01, 0x02, 0x03]))
        XCTAssertTrue(reassembler.chunkTrace().contains("0 offset=0 length=5 head=ffd80102"))
    }
}
