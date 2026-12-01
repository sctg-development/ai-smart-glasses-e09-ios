import Foundation

// MARK: - WAV container

/// Writes uncompressed PCM audio into a WAV container.
///
/// Used for two purposes: sending the glasses' decoded microphone audio to speech-to-text providers (they all
/// accept WAV), and generating the test tones played over A2DP.
public enum WAV {

    /// Builds a 16-bit mono PCM WAV file.
    ///
    /// - Parameters:
    ///   - samples: signed 16-bit samples.
    ///   - sampleRate: samples per second (16 000 for the glasses' microphone).
    /// - Returns: the complete file (44-byte header + data).
    public static func makeMono16(samples: [Int16], sampleRate: Int) -> Data {
        func le32(_ value: UInt32) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        func le16(_ value: UInt16) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        let dataSize = UInt32(samples.count * 2)
        var wav = Data("RIFF".utf8)
        wav.append(le32(36 + dataSize))
        wav.append(Data("WAVE".utf8))
        wav.append(Data("fmt ".utf8))
        wav.append(le32(16))                                   // fmt chunk size
        wav.append(le16(1))                                    // PCM
        wav.append(le16(1))                                    // mono
        wav.append(le32(UInt32(sampleRate)))
        wav.append(le32(UInt32(sampleRate * 2)))               // byte rate
        wav.append(le16(2))                                    // block align
        wav.append(le16(16))                                   // bits per sample
        wav.append(Data("data".utf8))
        wav.append(le32(dataSize))
        for sample in samples { wav.append(le16(UInt16(bitPattern: sample))) }
        return wav
    }

    /// Generates a sine tone as a WAV file.
    ///
    /// - Parameters:
    ///   - frequency: tone frequency in hertz (the audio experiment uses 440 Hz and 880 Hz).
    ///   - seconds: duration.
    ///   - sampleRate: defaults to 44.1 kHz, which every Bluetooth audio route accepts.
    ///   - amplitude: 0…1 of full scale; the default is moderate so a test does not hurt the ears.
    public static func tone(frequency: Double, seconds: Double, sampleRate: Int = 44_100, amplitude: Double = 0.25) -> Data {
        let count = Int(Double(sampleRate) * seconds)
        let samples = (0..<count).map { n -> Int16 in
            Int16(amplitude * 32_767 * sin(2 * Double.pi * frequency * Double(n) / Double(sampleRate)))
        }
        return makeMono16(samples: samples, sampleRate: sampleRate)
    }
}
