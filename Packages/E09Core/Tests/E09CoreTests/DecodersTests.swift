import XCTest
@testable import E09Core

/// Tests of the payload decoders, using values observed on the tested unit wherever one exists.
final class DecodersTests: XCTestCase {

    func testBatteryDecodesBCDNibbles() {
        XCTAssertEqual(BatteryStatus.decode([0x08, 0x02]), BatteryStatus(percent: 82, charging: false))
        XCTAssertEqual(BatteryStatus.decode([0x01, 0x00, 0x01]), BatteryStatus(percent: 10, charging: true))
        XCTAssertNil(BatteryStatus.decode([0x08]))
    }

    func testActionSyncFlagsForTheObservedButtonSignatures() throws {
        // Single press: isTakePhoto. Double: isTakeVideo. Triple: isTakeAudio (all measured on hardware).
        XCTAssertEqual(try XCTUnwrap(ActionSyncFlags.decode([1, 0, 0, 0, 0, 0, 0, 0, 0])).description, "isTakePhoto")
        XCTAssertEqual(try XCTUnwrap(ActionSyncFlags.decode([0, 0, 1, 0, 0, 0, 0, 0, 0])).description, "isTakeVideo")
        XCTAssertEqual(try XCTUnwrap(ActionSyncFlags.decode([0, 1, 0, 0, 0, 0, 0, 0, 0])).description, "isTakeAudio")
    }

    func testActionSyncFlagsForTouchSwipes() throws {
        let up = try XCTUnwrap(ActionSyncFlags.decode([0, 0, 0, 1, 0, 0, 0, 1, 0]))
        XCTAssertTrue(up.contains(.volumeUp))
        XCTAssertTrue(up.contains(.playMusic))
        XCTAssertEqual(up.description, "isVolumeUp, isPlayMusic")
    }

    func testActionSyncWithNoFlagsAndShortPayloads() throws {
        XCTAssertEqual(try XCTUnwrap(ActionSyncFlags.decode([0, 0, 0, 0, 0, 0, 0, 0, 0])).description, "(no flags set)")
        XCTAssertNil(ActionSyncFlags.decode([1, 0, 0]))
        XCTAssertTrue(try XCTUnwrap(ActionSyncFlags.decode([0, 0, 0, 0, 0, 0, 0, 0, 0, 1])).contains(.importMedia))
    }

    func testThumbnailCountAsObserved() {
        XCTAssertEqual(ThumbnailCount.decode([0x00, 0x06]), 6)
        XCTAssertEqual(ThumbnailCount.decode([0x00, 0x07]), 7)
        XCTAssertEqual(ThumbnailCount.hex([0x00, 0x07]), "0007")
        XCTAssertNil(ThumbnailCount.decode([]))
    }

    func testIdentityFromTheTestedUnit() {
        var identity = DeviceIdentity()
        // Raw PID/VID observed: 54 31 00 00 30 33 31 33  -> project "T1", customer "0313".
        identity.applyPidVid([0x54, 0x31, 0x00, 0x00, 0x30, 0x33, 0x31, 0x33])
        XCTAssertEqual(identity.project, "T1")
        XCTAssertEqual(identity.customer, "0313")
        XCTAssertEqual(identity.pidVidHex, "5431000030333133")
        identity.applyDeviceInfo([1, 5, 4, 1, 3, 4, 2])
        XCTAssertEqual(identity.btVersion, "1.5.4")
        XCTAssertEqual(identity.ispVersion, "1.3.4")
        XCTAssertEqual(identity.deviceVersion, 2)
        identity.applyCapabilities([0x00, 0x00, 0x04, 0x0A, 0xFF])
        XCTAssertEqual(identity.capabilityMask, 0x0000_040A)
    }

    func testShortIdentityPayloadsAreIgnored() {
        var identity = DeviceIdentity()
        identity.applyPidVid([0x54, 0x31])
        identity.applyDeviceInfo([1, 2])
        identity.applyCapabilities([1])
        XCTAssertNil(identity.project)
        XCTAssertNil(identity.btVersion)
        XCTAssertNil(identity.capabilityMask)
    }

    func testWifiSSIDStripsZeroPadding() {
        let payload = Array("DH-TwI-593BB8".utf8) + [0, 0, 0]
        XCTAssertEqual(WifiInfo.ssid(from: payload), "DH-TwI-593BB8")
        XCTAssertNil(WifiInfo.ssid(from: [0, 0]))
    }

    func testClockPayloadUsesLocalTimeAndYearMinus2000() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Paris"))
        // 2026-11-29 20:53:18 in Paris is 19:53:18 UTC.
        var utc = DateComponents(); utc.year = 2026; utc.month = 11; utc.day = 29; utc.hour = 19; utc.minute = 53; utc.second = 18
        utc.timeZone = TimeZone(identifier: "UTC")
        let date = try XCTUnwrap(Calendar(identifier: .gregorian).date(from: utc))
        XCTAssertEqual(E09Clock.payload(for: date, calendar: calendar), [26, 11, 29, 20, 53, 18])
    }

    func testAdvertisementClassification() {
        let company = Data([0xD6, 0x05, 0x01, 0x68])
        XCTAssertEqual(E09Advertisement.classify(localName: "E09-5DD9", manufacturerData: company), .strict)
        XCTAssertEqual(E09Advertisement.classify(localName: "E09-5DD9", manufacturerData: nil), .nameOnly)
        XCTAssertEqual(E09Advertisement.classify(localName: "Renamed", manufacturerData: company), .companyOnly)
        XCTAssertEqual(E09Advertisement.classify(localName: "BlackPad", manufacturerData: Data([0x4C, 0x00])), .none)
        XCTAssertEqual(E09Advertisement.classify(localName: nil, manufacturerData: Data([0xD6])), .none)
        XCTAssertLessThan(E09Advertisement.Match.nameOnly, .strict)
    }
}
