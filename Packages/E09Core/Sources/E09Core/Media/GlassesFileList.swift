import Foundation

// MARK: - File list of the glasses' Wi-Fi server

/// One entry of the `app/getfilelist` answer.
public struct GlassesFile: Equatable {
    /// Path relative to the server root, for example `EVENT/20261129205318736.jpg`. It already contains the
    /// folder, so the download URL is simply ``E09/Wifi/baseURL`` + `name`.
    public let name: String
    /// Size in bytes as reported by the list.
    public let size: Int64
    /// Creation timestamp string as reported (`createtimestr`, `yyyyMMddHHmmss`), or the XML `TIME` field.
    public let createdText: String
    /// Numeric type code (`type` in JSON, `ATTR` in XML). Photos live in `EVENT`; audio recordings appeared
    /// under a separate `AAC` folder on the tested unit.
    public let type: Int

    public init(name: String, size: Int64, createdText: String, type: Int) {
        self.name = name
        self.size = size
        self.createdText = createdText
        self.type = type
    }

    /// Whether the name ends in `.jpg` (case-insensitive).
    public var isJPEG: Bool { name.lowercased().hasSuffix(".jpg") }

    /// The creation date encoded in the file name (`yyyyMMddHHmmss` followed by milliseconds), interpreted in
    /// `timeZone`. The glasses stamp files with **their own clock**, which the app sets on connect, so this
    /// date can be compared with the phone's time at the moment a photo was triggered.
    ///
    /// - Parameter timeZone: the zone the glasses' clock was set in (the phone's zone, since the app sends local time).
    /// - Returns: the date, or `nil` if the name does not start with 14 digits.
    public func dateFromName(timeZone: TimeZone = .current) -> Date? {
        GlassesFile.date(fromFileName: name, timeZone: timeZone)
    }

    /// Parses the leading 14 digits of a file name's last path component.
    public static func date(fromFileName name: String, timeZone: TimeZone = .current) -> Date? {
        let base = (name as NSString).lastPathComponent
        let digits = base.prefix(14)
        guard digits.count == 14, digits.allSatisfy(\.isNumber) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyyMMddHHmmss"
        return formatter.date(from: String(digits))
    }
}

/// Parser for the file-list answer.
///
/// **JSON is what the tested unit sends** (confirmed on hardware):
/// ```json
/// {"result":0,"info":[{"folder":"EVENT","files":[{"name":"EVENT/2026...jpg","size":350,
///  "createtimestr":"20260719184934","type":1}],"count":4},{"folder":"AAC","files":[...]}]}
/// ```
/// The official Android app instead contains an XML parser (a flat sequence of `<File>` elements with `<NAME>`,
/// `<FPATH>`, `<SIZE>`, `<TIMECODE>`, `<TIME>`, `<ATTR>` children), presumably for another firmware variant;
/// it is kept as a fallback.
public enum GlassesFileListParser {

    public static func parse(_ body: String) -> [GlassesFile] {
        if let data = body.data(using: .utf8), let decoded = try? JSONDecoder().decode(JSONResponse.self, from: data) {
            return decoded.info.flatMap { folder in
                folder.files.map {
                    GlassesFile(name: $0.name, size: $0.size, createdText: $0.createtimestr, type: $0.type)
                }
            }
        }
        return XMLParserDelegateImpl.parse(body)
    }

    // MARK: JSON

    private struct JSONResponse: Decodable {
        struct Folder: Decodable {
            struct Entry: Decodable {
                let name: String
                let size: Int64
                let createtimestr: String
                let type: Int
            }
            let folder: String
            let files: [Entry]
        }
        let info: [Folder]
    }

    // MARK: XML

    private final class XMLParserDelegateImpl: NSObject, XMLParserDelegate {
        private var items: [GlassesFile] = []
        private var currentText = ""
        private var inFile = false
        private var name = "", time = ""
        private var size: Int64 = 0, attr = 0

        static func parse(_ xml: String) -> [GlassesFile] {
            guard let data = xml.data(using: .utf8) else { return [] }
            let delegate = XMLParserDelegateImpl()
            let parser = XMLParser(data: data)
            parser.delegate = delegate
            _ = parser.parse()
            return delegate.items
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            currentText = ""
            if elementName == "File" { inFile = true; name = ""; time = ""; size = 0; attr = 0 }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { currentText += string }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?) {
            guard inFile else { return }
            let text = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
            switch elementName {
            case "NAME": name = text
            case "SIZE": size = Int64(text) ?? 0
            case "TIME": time = text
            case "ATTR": attr = Int(text) ?? 0
            case "File":
                items.append(GlassesFile(name: name, size: size, createdText: time, type: attr))
                inFile = false
            default: break
            }
        }
    }
}
