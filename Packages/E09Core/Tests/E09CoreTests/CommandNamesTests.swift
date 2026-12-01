import XCTest
@testable import E09Core

final class CommandNamesTests: XCTestCase {
    func testKnownAndUnknownNames() {
        XCTAssertEqual(CommandNames.name(E09.Command.actionSync), "ACTION_SYNC")
        XCTAssertEqual(CommandNames.name(0x7E), "CMD_0x7E")
    }

    func testDescribeActionSyncAndMic() {
        let flags = CommandFrame(command: E09.Command.actionSync, payload: [1, 0, 0, 0, 0, 0, 0, 0, 0], checksumValid: true, lengthConsistent: true)
        XCTAssertEqual(CommandNames.describe(flags), "ACTION_SYNC{isTakePhoto}")
        let mic = CommandFrame(command: E09.Command.receiveVoiceData, payload: Array(repeating: 1, count: 40), checksumValid: true, lengthConsistent: true)
        XCTAssertEqual(CommandNames.describe(mic), "VOICE_DATA (40 bytes)")
        let count = CommandFrame(command: E09.Command.receiveThumbnailCount, payload: [0, 7], checksumValid: true, lengthConsistent: true)
        XCTAssertEqual(CommandNames.describe(count), "THUMBNAIL_COUNT_PUSH 0007")
    }
}
