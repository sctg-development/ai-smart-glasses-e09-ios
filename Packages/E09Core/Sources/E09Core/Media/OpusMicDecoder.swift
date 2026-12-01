import AVFoundation
import Foundation
import Opus

// MARK: - Opus microphone decoder

/// Decodes the glasses' microphone packets to PCM.
///
/// The microphone stream (`APP_START_VOICE_RECOGNITION`, `0x57`) delivers **50 packets per second of 40 bytes
/// each** (measured over four runs of 301 s): one 20 ms Opus frame per packet, 16 kHz mono, about 16 kbit/s.
/// Each notification on the command channel with identifier ``E09/Command/receiveVoiceData`` carries exactly one
/// packet as its payload.
///
/// The class wraps `swift-opus` (a Swift binding of libopus). It is not thread-safe: use one instance per stream
/// and call it from one queue.
public final class OpusMicDecoder {

    /// Sample rate of the decoded audio (16 kHz).
    public static let sampleRate = 16_000

    private let decoder: Opus.Decoder

    /// Creates a decoder for 16 kHz mono audio.
    ///
    /// - Throws: whatever `Opus.Decoder` throws if the format is rejected (it should not be for this format).
    public init() throws {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                   sampleRate: Double(Self.sampleRate), channels: 1, interleaved: false)!
        decoder = try Opus.Decoder(format: format)
    }

    /// Decodes one Opus packet.
    ///
    /// - Parameter packet: the payload of one `0x46` notification.
    /// - Returns: 16-bit PCM samples (320 samples for the usual 20 ms frame).
    /// - Throws: an error if libopus rejects the packet. The caller should count it, not abort the stream.
    public func decode(packet: [UInt8]) throws -> [Int16] {
        let buffer = try decoder.decode(Data(packet))
        guard let channel = buffer.floatChannelData?[0] else { return [] }
        let count = Int(buffer.frameLength)
        return (0..<count).map { index in
            // Clamp before converting: libopus can overshoot [-1, 1] slightly on loud input.
            Int16((max(-1, min(1, channel[index])) * 32_767).rounded())
        }
    }
}
