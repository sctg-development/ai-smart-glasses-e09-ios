import Foundation

// MARK: - Payload decoders
//
// Small, pure functions that turn the payload of a notification into a typed value. They never touch
// Bluetooth, so each one is covered by a unit test that uses real payloads captured from the glasses.

// MARK: Battery

/// Battery state as answered to ``E09/Command/getBattery``.
public struct BatteryStatus: Equatable {
    /// Charge level, 0–100.
    public let percent: Int
    /// `true` if the optional third byte says the glasses are charging.
    public let charging: Bool

    /// Decodes the answer to `GET_BATTERY`.
    ///
    /// The level is **BCD by nibble**: byte 0 holds the tens in its low nibble and byte 1 the units in its
    /// low nibble (so `01 05` means 15 %). A third byte equal to `1` means "charging".
    /// The spontaneous battery push (``E09/Command/batteryPush``) uses a *different* encoding and must not be
    /// decoded with this function.
    ///
    /// - Parameter payload: the payload of the `0x17` answer.
    /// - Returns: the decoded state, or `nil` if the payload has fewer than two bytes.
    public static func decode(_ payload: [UInt8]) -> BatteryStatus? {
        guard payload.count >= 2 else { return nil }
        let percent = Int(payload[0] & 0x0F) * 10 + Int(payload[1] & 0x0F)
        return BatteryStatus(percent: percent, charging: payload.count >= 3 && payload[2] == 1)
    }
}

// MARK: ACTION_SYNC

/// One flag of the `ACTION_SYNC` notification, in wire order (index = byte offset in the payload).
public enum ActionFlag: Int, CaseIterable, Equatable {
    case takePhoto = 0, takeAudio, takeVideo, volumeUp, volumeDown, nod, shakeHand, playMusic, wear, importMedia

    /// The flag's name as used by the official app (`isTakePhoto`, `isVolumeUp`, ...).
    public var name: String {
        switch self {
        case .takePhoto: return "isTakePhoto"
        case .takeAudio: return "isTakeAudio"
        case .takeVideo: return "isTakeVideo"
        case .volumeUp: return "isVolumeUp"
        case .volumeDown: return "isVolumeDown"
        case .nod: return "isNod"
        case .shakeHand: return "isShakeHand"
        case .playMusic: return "isPlayMusic"
        case .wear: return "isWear"
        case .importMedia: return "isImport"
        }
    }
}

/// The set of flags raised by one `ACTION_SYNC` notification.
///
/// What was verified on hardware (one unit): the physical button raises `isTakePhoto` (single press),
/// `isTakeVideo` (double) and `isTakeAudio` (triple); touch swipes raise `isVolumeUp`/`isVolumeDown`
/// (with the direction **opposite** to the configured assignment); a tap raises `isPlayMusic`.
/// `isNod`, `isShakeHand` and `isWear` were never seen reproducibly.
public struct ActionSyncFlags: Equatable {
    /// The raised flags, in wire order.
    public let active: [ActionFlag]

    /// Decodes an `ACTION_SYNC` payload: nine booleans at bytes 0–8, plus an optional tenth (`isImport`).
    ///
    /// - Parameter payload: payload of the `0x45` notification.
    /// - Returns: the flags, or `nil` if the payload has fewer than nine bytes.
    public static func decode(_ payload: [UInt8]) -> ActionSyncFlags? {
        guard payload.count >= 9 else { return nil }
        var flags: [ActionFlag] = []
        for flag in ActionFlag.allCases where flag.rawValue < payload.count && payload[flag.rawValue] == 1 {
            flags.append(flag)
        }
        return ActionSyncFlags(active: flags)
    }

    /// Human-readable list, e.g. `"isVolumeUp, isPlayMusic"`, or `"(no flags set)"`.
    public var description: String {
        active.isEmpty ? "(no flags set)" : active.map(\.name).joined(separator: ", ")
    }

    public func contains(_ flag: ActionFlag) -> Bool { active.contains(flag) }
}

// MARK: Thumbnail count

/// Decoder for the thumbnail-count answer/push (`0x42`).
public enum ThumbnailCount {
    /// Interprets the payload as a big-endian unsigned integer.
    ///
    /// Only two values were ever observed (`00 06` then `00 07`, i.e. 6 then 7 stored items), so "big-endian
    /// unsigned" is the simplest reading that fits, **not** a verified format. Callers that need certainty
    /// should compare raw payloads (see ``hex(_:)``) rather than rely on the number.
    ///
    /// - Parameter payload: payload of the `0x42` notification (at most 4 bytes are used).
    /// - Returns: the count, or `nil` for an empty payload.
    public static func decode(_ payload: [UInt8]) -> Int? {
        guard !payload.isEmpty else { return nil }
        return payload.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
    }

    /// Lower-case hex rendering of a payload, e.g. `"0007"`.
    public static func hex(_ payload: [UInt8]) -> String {
        payload.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: Identity

/// Static facts about one pair of glasses, assembled from several queries.
public struct DeviceIdentity: Equatable {
    /// Four-character project code (`T1` on the tested unit).
    public var project: String?
    /// Four-character customer code (`0313` on the tested unit); looks like a white-label code.
    public var customer: String?
    /// Raw `CUSTOMER_PID_VID` payload in hex, kept because the field layout is only partly understood.
    public var pidVidHex: String?
    /// Bluetooth-chip firmware version `a.b.c`.
    public var btVersion: String?
    /// Image-signal-processor firmware version `a.b.c`.
    public var ispVersion: String?
    /// Device version byte.
    public var deviceVersion: Int?
    /// Capability bit mask from `GET_SUPPORT_FUNCTION` (first four bytes, big-endian).
    public var capabilityMask: UInt32?

    public init() {}

    /// Applies the answer to ``E09/Command/customerPidVid``: bytes 0–3 are the project, 4–7 the customer,
    /// as text with zero padding removed.
    public mutating func applyPidVid(_ payload: [UInt8]) {
        pidVidHex = ThumbnailCount.hex(payload)
        guard payload.count >= 8 else { return }
        func text(_ slice: ArraySlice<UInt8>) -> String {
            String(decoding: slice.filter { $0 != 0 }, as: UTF8.self)
        }
        project = text(payload[0..<4])
        customer = text(payload[4..<8])
    }

    /// Applies the answer to ``E09/Command/getDeviceInfo``: bytes 0–2 Bluetooth firmware, 3–5 ISP firmware, 6 device version.
    public mutating func applyDeviceInfo(_ payload: [UInt8]) {
        guard payload.count >= 7 else { return }
        btVersion = "\(payload[0]).\(payload[1]).\(payload[2])"
        ispVersion = "\(payload[3]).\(payload[4]).\(payload[5])"
        deviceVersion = Int(payload[6])
    }

    /// Applies the answer to ``E09/Command/getSupportFunction``: the first four bytes as a big-endian mask.
    public mutating func applyCapabilities(_ payload: [UInt8]) {
        guard payload.count >= 4 else { return }
        capabilityMask = payload.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }
}

// MARK: Wi-Fi info

/// Decoder for the access-point announcement (`0x25`).
public enum WifiInfo {
    /// The SSID, as ASCII with trailing zero padding removed (`DH-TwI-593BB8` on the tested unit).
    ///
    /// - Parameter payload: payload of the `0x25` notification.
    /// - Returns: the SSID, or `nil` if it is empty.
    public static func ssid(from payload: [UInt8]) -> String? {
        var bytes = payload
        while bytes.last == 0 { bytes.removeLast() }
        guard !bytes.isEmpty else { return nil }
        return String(bytes: bytes, encoding: .utf8)
    }
}

// MARK: Clock

/// Builder of the clock-synchronisation payload.
///
/// The official app sends `TIME` on every connection (`HomeFragment`: `setTime(System.currentTimeMillis())`):
/// year − 2000, month, day, hour, minute, second, all in the phone's **local** time. The glasses acknowledge it
/// in about 50 ms and name stored media with their own clock, so a correct clock lets a client identify a
/// freshly stored photo by its file name.
public enum E09Clock {
    /// - Parameters:
    ///   - date: the instant to encode (normally `Date()`).
    ///   - calendar: calendar and time zone used to split the date; defaults to the user's current one.
    /// - Returns: the six payload bytes. The year is clamped to the byte range (valid until 2255).
    public static func payload(for date: Date, calendar: Calendar = .current) -> [UInt8] {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        func byte(_ value: Int?, offset: Int = 0) -> UInt8 { UInt8(clamping: (value ?? 0) + offset) }
        return [byte(c.year, offset: -2000), byte(c.month), byte(c.day), byte(c.hour), byte(c.minute), byte(c.second)]
    }
}

// MARK: Advertisement

/// Recognition of the glasses at scan time.
///
/// The `AA12` service is **not advertised**, so the only static discriminators are the local name
/// (`E09-` followed by four hex digits) and the manufacturer data, whose company identifier is `0x05D6`
/// (bytes `D6 05`, little-endian). On the tested unit the first 13 manufacturer bytes were identical in every
/// read and the rest varied. A client should still confirm the identity after connecting (service `AA12` present,
/// project code `T1`).
public struct E09Advertisement: Equatable {
    /// How strongly an advertisement looks like an E09.
    public enum Match: Int, Comparable {
        /// Neither the name nor the company identifier matches.
        case none = 0
        /// The name starts with `E09-` but the manufacturer data is absent or different.
        case nameOnly = 1
        /// The company identifier matches but the name does not (for example a renamed device).
        case companyOnly = 2
        /// Both match: the identification the research recommends.
        case strict = 3

        public static func < (lhs: Match, rhs: Match) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// Company identifier carried by the manufacturer data of the tested unit.
    public static let companyIdentifier: UInt16 = 0x05D6
    /// Local-name prefix of the tested unit.
    public static let namePrefix = "E09-"

    /// Classifies one advertisement.
    ///
    /// - Parameters:
    ///   - localName: the advertised or peripheral name, if any.
    ///   - manufacturerData: raw manufacturer-specific data (company identifier first, little-endian).
    public static func classify(localName: String?, manufacturerData: Data?) -> Match {
        let nameOK = localName?.hasPrefix(namePrefix) ?? false
        var companyOK = false
        if let data = manufacturerData, data.count >= 2 {
            let bytes = [UInt8](data.prefix(2))
            companyOK = (UInt16(bytes[1]) << 8 | UInt16(bytes[0])) == companyIdentifier
        }
        switch (nameOK, companyOK) {
        case (true, true): return .strict
        case (true, false): return .nameOnly
        case (false, true): return .companyOnly
        case (false, false): return .none
        }
    }
}
