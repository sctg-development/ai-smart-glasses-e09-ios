import Foundation

// MARK: - Minimal JPEG inspection

/// Tiny JPEG helpers that avoid pulling in an image library.
///
/// They answer the two questions the photo pipeline needs: "does this look like a complete JPEG?" and
/// "what size is it?" (the BLE preview is 320×180, the stored photo 3200×2400).
public enum JPEG {

    /// Whether `data` starts with the SOI marker (`FF D8`) and ends with the EOI marker (`FF D9`),
    /// ignoring trailing zero padding.
    ///
    /// The glasses append a few `00` bytes after the EOI marker (three were seen on the BLE preview), so a
    /// naive "last two bytes" test would reject good images. This check catches truncated captures and
    /// over-long reassemblies without decoding anything.
    ///
    /// - Parameter data: the candidate image.
    public static func isTerminated(_ data: Data) -> Bool {
        guard data.count >= 4, data[data.startIndex] == 0xFF, data[data.startIndex + 1] == 0xD8 else { return false }
        var end = data.endIndex
        while end > data.startIndex, data[end - 1] == 0x00 { end -= 1 }
        return end - data.startIndex >= 2 && data[end - 2] == 0xFF && data[end - 1] == 0xD9
    }

    /// Reads the pixel size from the first start-of-frame marker.
    ///
    /// Walks the marker segments after SOI until it meets `SOF0…SOF15` (excluding `DHT`, `JPG` and `DAC`,
    /// which share the numeric range but carry no frame size).
    ///
    /// - Parameter data: a JPEG (it may be incomplete as long as the header is present).
    /// - Returns: width and height, or `nil` if no frame header is found.
    public static func dimensions(_ data: Data) -> (width: Int, height: Int)? {
        let b = [UInt8](data)
        guard b.count > 4, b[0] == 0xFF, b[1] == 0xD8 else { return nil }
        var i = 2
        while i + 9 < b.count {
            guard b[i] == 0xFF else { i += 1; continue }
            let marker = b[i + 1]
            if marker == 0xFF { i += 1; continue }                       // fill byte
            if marker == 0xD8 || marker == 0x01 || (0xD0...0xD7).contains(marker) { i += 2; continue }  // no length field
            let length = (Int(b[i + 2]) << 8) | Int(b[i + 3])
            if (0xC0...0xCF).contains(marker), marker != 0xC4, marker != 0xC8, marker != 0xCC {
                let height = (Int(b[i + 5]) << 8) | Int(b[i + 6])
                let width = (Int(b[i + 7]) << 8) | Int(b[i + 8])
                return (width, height)
            }
            i += 2 + length
        }
        return nil
    }
}
