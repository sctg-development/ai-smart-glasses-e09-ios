import Foundation

// MARK: - Frame codec

/// A decoded command-channel frame (glasses → phone).
public struct CommandFrame: Equatable {
    /// Command identifier (byte 4 of the frame).
    public let command: UInt8
    /// Payload bytes (everything between the identifier and the trailing checksum).
    public let payload: [UInt8]
    /// Whether the trailing byte equals the byte-sum of identifier + payload.
    /// The checksum is a plain sum (not a CRC), so it only catches transmission errors.
    public let checksumValid: Bool
    /// Whether the declared length field matches the number of bytes actually received.
    /// A mismatch is reported rather than rejected, because the research tool never relied on this field.
    public let lengthConsistent: Bool

    public init(command: UInt8, payload: [UInt8], checksumValid: Bool, lengthConsistent: Bool) {
        self.command = command
        self.payload = payload
        self.checksumValid = checksumValid
        self.lengthConsistent = lengthConsistent
    }
}

/// A decoded file-channel frame (`AA15` notifications: photo start / chunk / end).
public struct FileFrame: Equatable {
    /// File-channel command: ``E09/Command/photoStart``, ``E09/Command/photoTransfer`` or ``E09/Command/photoEnd``.
    public let command: UInt8
    /// Payload bytes between the identifier and the checksum/footer.
    public let payload: [UInt8]

    public init(command: UInt8, payload: [UInt8]) {
        self.command = command
        self.payload = payload
    }
}

/// Builds and parses the two frame formats of the E09 protocol.
///
/// **Command frames** (both directions):
/// ```
/// phone → glasses:  AB 55 | LL LL | CMD | payload… | SUM
/// glasses → phone:  AC 55 | LL LL | CMD | payload… | SUM
/// ```
/// `LL LL` is a big-endian count of the bytes that follow it (`CMD` + payload + `SUM`), and `SUM` is the
/// low byte of `CMD + sum(payload)`. Known frames from the protocol document are used as unit-test vectors:
/// `GET_BATTERY` is `AB 55 00 02 17 17` and `TAKE_PHOTO` (param `0x31`) is `AB 55 00 03 22 31 53`.
///
/// **File frames** (`AA15` only): `52 58 | LL LL | CMD | payload… | CRC | footer(2)`.
public enum FrameCodec {

    /// Byte-sum checksum of a command identifier and its payload.
    ///
    /// - Parameters:
    ///   - command: command identifier.
    ///   - payload: payload bytes (may be empty).
    /// - Returns: the low byte of the sum (arithmetic wraps, it never traps).
    public static func checksum(command: UInt8, payload: [UInt8]) -> UInt8 {
        payload.reduce(command) { $0 &+ $1 }
    }

    /// Builds a phone → glasses command frame.
    ///
    /// - Parameters:
    ///   - command: command identifier, see ``E09/Command``.
    ///   - payload: parameter bytes; most commands take a single byte, many take none.
    /// - Returns: the bytes to write on the command characteristic.
    public static func makeCommand(_ command: UInt8, payload: [UInt8] = []) -> [UInt8] {
        let length = 1 + payload.count + 1                       // command + payload + checksum
        var frame = E09.Framing.phoneToGlasses
        frame.append(UInt8((length >> 8) & 0xFF))
        frame.append(UInt8(length & 0xFF))
        frame.append(command)
        frame.append(contentsOf: payload)
        frame.append(checksum(command: command, payload: payload))
        return frame
    }

    /// Parses a glasses → phone command frame without logging or throwing.
    ///
    /// The microphone stream delivers about 50 frames per second, so this function is silent on purpose:
    /// a malformed frame returns `nil` and the caller decides whether that deserves a log line.
    ///
    /// - Parameter bytes: the value of one notification on the command characteristic.
    /// - Returns: the decoded frame, or `nil` if the bytes are too short or do not start with `AC 55`.
    ///   A bad checksum does **not** yield `nil`; check ``CommandFrame/checksumValid``.
    public static func parseCommand(_ bytes: [UInt8]) -> CommandFrame? {
        guard bytes.count >= 6, bytes[0] == E09.Framing.glassesToPhone[0], bytes[1] == E09.Framing.glassesToPhone[1]
        else { return nil }
        let declaredLength = (Int(bytes[2]) << 8) | Int(bytes[3])
        let payload = Array(bytes[5..<(bytes.count - 1)])
        let expected = checksum(command: bytes[4], payload: payload)
        return CommandFrame(
            command: bytes[4],
            payload: payload,
            checksumValid: bytes[bytes.count - 1] == expected,
            lengthConsistent: declaredLength == bytes.count - 4
        )
    }

    /// Parses a file-channel frame (`AA15`).
    ///
    /// Layout: `52 58 | LL LL | CMD | payload… | CRC | footer(2)`; the minimum is 8 bytes. The checksum of
    /// file frames is not verified (the research tool never did, and it never caused a problem).
    ///
    /// - Parameter bytes: the value of one notification on the file characteristic.
    /// - Returns: the decoded frame, or `nil` if the bytes are too short or do not start with `52 58`.
    public static func parseFile(_ bytes: [UInt8]) -> FileFrame? {
        guard bytes.count >= 8, bytes[0] == E09.Framing.file[0], bytes[1] == E09.Framing.file[1] else { return nil }
        let crcIndex = bytes.count - 3                           // two footer bytes follow the checksum
        guard crcIndex >= 5 else { return nil }
        return FileFrame(command: bytes[4], payload: Array(bytes[5..<crcIndex]))
    }
}
