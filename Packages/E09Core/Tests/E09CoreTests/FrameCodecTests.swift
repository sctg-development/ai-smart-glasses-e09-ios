import XCTest
@testable import E09Core

/// Frame codec tests. The vectors come from the protocol document (worked frame examples) and from payloads
/// captured on real glasses, so a regression here means the app can no longer talk to the hardware.
final class FrameCodecTests: XCTestCase {

    func testGetBatteryFrameMatchesTheDocumentedVector() {
        // AB 55 | 00 02 | 17 | 17   (length 2 = command + checksum; checksum = 0x17)
        XCTAssertEqual(FrameCodec.makeCommand(E09.Command.getBattery), [0xAB, 0x55, 0x00, 0x02, 0x17, 0x17])
    }

    func testTakePhotoFrameMatchesTheDocumentedVector() {
        // AB 55 | 00 03 | 22 31 | 53   (checksum = 0x22 + 0x31)
        XCTAssertEqual(FrameCodec.makeCommand(E09.Command.takePhoto, payload: [E09.Param.takePhotoHighQuality]),
                       [0xAB, 0x55, 0x00, 0x03, 0x22, 0x31, 0x53])
    }

    func testChecksumWrapsInsteadOfTrapping() {
        XCTAssertEqual(FrameCodec.checksum(command: 0xFF, payload: [0xFF, 0x02]), 0x00)   // 0x200 -> low byte
    }

    func testParseCommandAcceptsAValidGlassesFrame() throws {
        // Battery answer: 82 % -> BCD nibbles 08 02, not charging.
        let body: [UInt8] = [0x17, 0x08, 0x02, 0x00]
        var frame: [UInt8] = [0xAC, 0x55, 0x00, UInt8(body.count + 1)]
        frame += body
        frame.append(FrameCodec.checksum(command: 0x17, payload: [0x08, 0x02, 0x00]))
        let parsed = try XCTUnwrap(FrameCodec.parseCommand(frame))
        XCTAssertEqual(parsed.command, 0x17)
        XCTAssertEqual(parsed.payload, [0x08, 0x02, 0x00])
        XCTAssertTrue(parsed.checksumValid)
        XCTAssertTrue(parsed.lengthConsistent)
    }

    func testParseCommandReportsABadChecksumWithoutRejectingTheFrame() throws {
        let frame: [UInt8] = [0xAC, 0x55, 0x00, 0x03, 0x22, 0x01, 0x99]
        let parsed = try XCTUnwrap(FrameCodec.parseCommand(frame))
        XCTAssertFalse(parsed.checksumValid)
    }

    func testParseCommandRejectsWrongStartMarkerAndShortFrames() {
        XCTAssertNil(FrameCodec.parseCommand([0xAB, 0x55, 0x00, 0x02, 0x17, 0x17]), "phone->glasses frames are not glasses frames")
        XCTAssertNil(FrameCodec.parseCommand([0xAC, 0x55, 0x00]))
        XCTAssertNil(FrameCodec.parseCommand([]))
    }

    func testParseFileFrame() throws {
        // 52 58 | 00 07 | 97 | payload(4) | crc | footer(2)
        let bytes: [UInt8] = [0x52, 0x58, 0x00, 0x07, 0x97, 0x00, 0x00, 0x2E, 0xA0, 0x11, 0x0D, 0x0A]
        let frame = try XCTUnwrap(FrameCodec.parseFile(bytes))
        XCTAssertEqual(frame.command, E09.Command.photoStart)
        XCTAssertEqual(frame.payload, [0x00, 0x00, 0x2E, 0xA0])
        XCTAssertNil(FrameCodec.parseFile([0x52, 0x58, 0x00]))
        XCTAssertNil(FrameCodec.parseFile([0xAC, 0x55, 0x00, 0x07, 0x97, 0, 0, 0, 0, 0, 0, 0]))
    }
}
