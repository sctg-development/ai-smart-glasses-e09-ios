import AVFoundation
import Opus
import XCTest
@testable import E09Core

/// Tests of the Wi-Fi file list parser, WAV writer, statistics and the Opus microphone decoder.
final class MediaTests: XCTestCase {

    // MARK: File list

    func testJSONFileListFromTheGlasses() throws {
        let body = """
        {"result":0,"info":[{"folder":"EVENT","files":[
          {"name":"EVENT/20261129205318736.jpg","size":403560,"createtimestr":"20261129205318","type":1},
          {"name":"EVENT/20261129205000100.mp4","size":9000000,"createtimestr":"20261129205000","type":2}],"count":2},
         {"folder":"AAC","files":[{"name":"AAC/20261129204000000.aac","size":50000,"createtimestr":"20261129204000","type":3}],"count":1}]}
        """
        let files = GlassesFileListParser.parse(body)
        XCTAssertEqual(files.count, 3)
        XCTAssertEqual(files.filter(\.isJPEG).map(\.name), ["EVENT/20261129205318736.jpg"])
        XCTAssertEqual(files[0].size, 403_560)
    }

    func testXMLFileListFallback() {
        let body = """
        <Root><File><NAME>EVENT/20260101000000000.jpg</NAME><FPATH>/x</FPATH><SIZE>12</SIZE><TIMECODE>1</TIMECODE><TIME>20260101000000</TIME><ATTR>1</ATTR></File></Root>
        """
        let files = GlassesFileListParser.parse(body)
        XCTAssertEqual(files.map(\.name), ["EVENT/20260101000000000.jpg"])
        XCTAssertEqual(files.first?.size, 12)
    }

    func testGarbageFileListIsEmpty() {
        XCTAssertTrue(GlassesFileListParser.parse("not a list").isEmpty)
    }

    func testFileNameDateIsReadInTheGivenTimeZone() throws {
        let paris = try XCTUnwrap(TimeZone(identifier: "Europe/Paris"))
        let date = try XCTUnwrap(GlassesFile.date(fromFileName: "EVENT/20261129205318736.jpg", timeZone: paris))
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = paris
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        XCTAssertEqual([c.year, c.month, c.day, c.hour, c.minute, c.second], [2026, 11, 29, 20, 53, 18])
        XCTAssertNil(GlassesFile.date(fromFileName: "EVENT/notadate.jpg"))
    }

    // MARK: WAV

    func testWAVHeaderDescribesTheSamples() {
        let wav = WAV.makeMono16(samples: [0, 1000, -1000, 32_767], sampleRate: 16_000)
        XCTAssertEqual(wav.count, 44 + 8)
        XCTAssertEqual(String(decoding: wav.prefix(4), as: UTF8.self), "RIFF")
        XCTAssertEqual(String(decoding: wav[8..<12], as: UTF8.self), "WAVE")
        XCTAssertEqual(wav.subdata(in: 24..<28), Data([0x80, 0x3E, 0x00, 0x00]), "16 000 Hz little-endian")
    }

    func testToneLengthMatchesDuration() {
        let wav = WAV.tone(frequency: 440, seconds: 0.5, sampleRate: 8_000)
        XCTAssertEqual(wav.count, 44 + 4_000 * 2)
    }

    // MARK: Statistics

    func testStatistics() {
        XCTAssertEqual(Stats.percentile([5, 1, 3, 2, 4], 0.5), 3)
        XCTAssertEqual(Stats.percentile([5, 1, 3, 2, 4], 0.95), 5)
        XCTAssertNil(Stats.percentile([], 0.5))
        XCTAssertEqual(Stats.summary([])["count"] as? Int, 0)
        XCTAssertEqual(Stats.summary([2, 4])["max"] as? Double, 4)
    }

    // MARK: Opus

    func testOpusMicDecoderRoundTrip() throws {
        // Encode one 20 ms frame of a 440 Hz tone at 16 kHz mono (the glasses' format), then decode it.
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false))
        let encoder = try Opus.Encoder(format: format, application: .voip)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 320))
        buffer.frameLength = 320
        let channel = try XCTUnwrap(buffer.floatChannelData?[0])
        for n in 0..<320 { channel[n] = Float(0.5 * sin(2 * Double.pi * 440 * Double(n) / 16_000)) }
        var packet = Data(count: 200)
        let written = try encoder.encode(buffer, to: &packet)
        let decoder = try OpusMicDecoder()
        let pcm = try decoder.decode(packet: [UInt8](packet.prefix(written)))
        XCTAssertEqual(pcm.count, 320)
        XCTAssertGreaterThan(pcm.map { abs(Int($0)) }.max() ?? 0, 4_000, "the decoded tone must not be silence")
    }
}
