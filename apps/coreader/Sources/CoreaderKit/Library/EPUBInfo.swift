import Foundation
#if canImport(Compression)
import Compression
#endif

/// The title, authors and cover an EPUB names for itself, read straight from the zip (no
/// extraction, nothing is written). Used when a book arrives on the phone, where there is
/// no web view to ask. Anything missing or unusual (encrypted, Zip64, no OPF) gives nil
/// fields, and the importer falls back to the file name.
public struct EPUBInfo: Sendable, Equatable {
    public var title: String?
    public var authors: [String] = []
    public var language: String?
    public var summary: String?
    public var publisher: String?
    public var year: Int?
    public var cover: Data?
    public var coverExtension: String = "jpg"

    public init() {}

    public static func read(from file: URL) -> EPUBInfo? {
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe),
              let zip = ZipDirectory(data) else { return nil }
        guard let container = zip.contents(of: "META-INF/container.xml"),
              let opfPath = XMLAttributeFinder.firstValue(of: "full-path", element: "rootfile", in: container),
              let opfData = zip.contents(of: opfPath) else { return nil }
        let opf = OPFParser.parse(opfData)
        var info = EPUBInfo()
        info.title = opf.title
        info.authors = opf.authors
        info.language = opf.language
        info.summary = opf.summary
        info.publisher = opf.publisher
        info.year = opf.year
        if let href = opf.coverHref {
            let base = (opfPath as NSString).deletingLastPathComponent
            let path = ((base as NSString).appendingPathComponent(href.removingPercentEncoding ?? href) as NSString).standardizingPath
            if let image = zip.contents(of: path), image.count < 8_000_000 {
                info.cover = image
                info.coverExtension = (path as NSString).pathExtension.lowercased() == "png" ? "png" : "jpg"
            }
        }
        return info
    }
}

private enum XMLAttributeFinder {
    static func firstValue(of attribute: String, element: String, in data: Data) -> String? {
        final class Delegate: NSObject, XMLParserDelegate {
            let element: String, attribute: String
            var found: String?
            init(element: String, attribute: String) { self.element = element; self.attribute = attribute }
            func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
                if found == nil, name == element, let value = attributes[attribute] { found = value; parser.abortParsing() }
            }
        }
        let delegate = Delegate(element: element, attribute: attribute)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.found
    }
}

/// The Dublin Core fields and cover pointer of a package document.
private final class OPFParser: NSObject, XMLParserDelegate {
    private(set) var title: String?
    private(set) var authors: [String] = []
    private(set) var language: String?
    private(set) var summary: String?
    private(set) var publisher: String?
    private(set) var year: Int?
    private var coverID: String?
    private var items: [String: (href: String, properties: String, type: String)] = [:]
    private var element = ""
    private var text = ""

    static func parse(_ data: Data) -> OPFParser {
        let parser = OPFParser()
        let xml = XMLParser(data: data)
        xml.delegate = parser
        xml.parse()
        return parser
    }

    var coverHref: String? {
        if let item = items.values.first(where: { $0.properties.split(separator: " ").contains("cover-image") }) { return item.href }
        if let id = coverID, let item = items[id], item.type.hasPrefix("image/") { return item.href }
        return nil
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        element = name
        text = ""
        switch name {
        case "item":
            if let id = attributes["id"], let href = attributes["href"] {
                items[id] = (href, attributes["properties"] ?? "", attributes["media-type"] ?? "")
            }
        case "meta":
            if attributes["name"] == "cover", let content = attributes["content"] { coverID = content }
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        switch name {
        case "dc:title": if title == nil { title = value }
        case "dc:creator": authors.append(value)
        case "dc:language": if language == nil { language = value }
        case "dc:description": if summary == nil { summary = value }
        case "dc:publisher": if publisher == nil { publisher = value }
        case "dc:date": if year == nil { year = Int(value.prefix(4)) }
        default: break
        }
    }
}

/// Just enough of the zip format to pull named files out: the central directory, stored and
/// deflated entries. No Zip64, no encryption.
struct ZipDirectory {
    private struct Entry { var method: UInt16; var compressed: Int; var size: Int; var offset: Int }
    private let data: Data
    private var entries: [String: Entry] = [:]

    init?(_ data: Data) {
        self.data = data
        guard data.count >= 22 else { return nil }
        // The end-of-central-directory record is in the last 64 KB (a comment can follow it).
        var end: Int?
        var i = data.count - 22
        while i >= max(0, data.count - 22 - 65_535) {
            if data.u32(i) == 0x0605_4b50 { end = i; break }
            i -= 1
        }
        guard let end else { return nil }
        let count = Int(data.u16(end + 10))
        var position = Int(data.u32(end + 16))
        for _ in 0..<count {
            guard position + 46 <= data.count, data.u32(position) == 0x0201_4b50 else { return nil }
            let nameLength = Int(data.u16(position + 28)), extra = Int(data.u16(position + 30)), comment = Int(data.u16(position + 32))
            guard position + 46 + nameLength <= data.count else { return nil }
            let name = String(decoding: data[(data.startIndex + position + 46)..<(data.startIndex + position + 46 + nameLength)], as: UTF8.self)
            entries[name] = Entry(method: data.u16(position + 10), compressed: Int(data.u32(position + 20)), size: Int(data.u32(position + 24)),
                                  offset: Int(data.u32(position + 42)))
            position += 46 + nameLength + extra + comment
        }
    }

    func contents(of name: String) -> Data? {
        guard let entry = entries[name], entry.offset + 30 <= data.count, data.u32(entry.offset) == 0x0403_4b50 else { return nil }
        let start = entry.offset + 30 + Int(data.u16(entry.offset + 26)) + Int(data.u16(entry.offset + 28))
        guard start + entry.compressed <= data.count, entry.size < 64_000_000 else { return nil }
        let raw = data.subdata(in: (data.startIndex + start)..<(data.startIndex + start + entry.compressed))
        switch entry.method {
        case 0: return raw
        case 8: return Self.inflate(raw, size: entry.size)
        default: return nil
        }
    }

    private static func inflate(_ raw: Data, size: Int) -> Data? {
        #if canImport(Compression)
        guard size > 0 else { return Data() }
        var out = Data(count: size)
        let written = out.withUnsafeMutableBytes { dst in
            raw.withUnsafeBytes { src in
                compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, size, src.bindMemory(to: UInt8.self).baseAddress!, raw.count, nil, COMPRESSION_ZLIB)
            }
        }
        return written == size ? out : nil
        #else
        return nil
        #endif
    }
}

private extension Data {
    func u16(_ at: Int) -> UInt16 { UInt16(self[startIndex + at]) | UInt16(self[startIndex + at + 1]) << 8 }
    func u32(_ at: Int) -> UInt32 { UInt32(u16(at)) | UInt32(u16(at + 2)) << 16 }
}
