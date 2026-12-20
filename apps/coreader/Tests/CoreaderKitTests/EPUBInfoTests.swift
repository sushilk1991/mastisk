import Foundation
import Testing
@testable import CoreaderKit

@Suite("EPUB metadata from the zip")
struct EPUBInfoTests {
    /// A zip with stored entries, which is all the reader needs to find the files.
    private static func zip(_ files: [(String, Data)]) -> Data {
        var out = Data(), central = Data()
        func le<T: FixedWidthInteger>(_ v: T) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        for (name, body) in files {
            let offset = out.count
            let n = Data(name.utf8)
            out += le(UInt32(0x0403_4b50)) + le(UInt16(20)) + le(UInt16(0)) + le(UInt16(0)) + le(UInt32(0)) + le(UInt32(0))
            out += le(UInt32(body.count)) + le(UInt32(body.count)) + le(UInt16(n.count)) + le(UInt16(0)) + n + body
            central += le(UInt32(0x0201_4b50)) + le(UInt16(20)) + le(UInt16(20)) + le(UInt16(0)) + le(UInt16(0)) + le(UInt32(0)) + le(UInt32(0))
            central += le(UInt32(body.count)) + le(UInt32(body.count)) + le(UInt16(n.count)) + le(UInt16(0)) + le(UInt16(0))
            central += le(UInt16(0)) + le(UInt16(0)) + le(UInt32(0)) + le(UInt32(offset)) + n
        }
        let start = out.count
        out += central
        out += le(UInt32(0x0605_4b50)) + le(UInt16(0)) + le(UInt16(0)) + le(UInt16(files.count)) + le(UInt16(files.count))
        out += le(UInt32(central.count)) + le(UInt32(start)) + le(UInt16(0))
        return out
    }

    @Test func readsTitleAuthorsAndCover() throws {
        let container = #"<?xml version="1.0"?><container><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>"#
        let opf = """
        <?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
        <dc:title>The Test Book</dc:title><dc:creator>Ada Writer</dc:creator><dc:creator>Bo Second</dc:creator>
        <dc:language>en</dc:language><dc:date>2019-05-01</dc:date><meta name="cover" content="cov"/></metadata>
        <manifest><item id="cov" href="img/cover%20art.png" media-type="image/png"/><item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/></manifest></package>
        """
        let png = Data([0x89, 0x50, 0x4e, 0x47])
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("info-\(UUID().uuidString).epub")
        defer { try? FileManager.default.removeItem(at: file) }
        try Self.zip([("mimetype", Data("application/epub+zip".utf8)), ("META-INF/container.xml", Data(container.utf8)),
                      ("OEBPS/content.opf", Data(opf.utf8)), ("OEBPS/img/cover art.png", png)]).write(to: file)

        let info = try #require(EPUBInfo.read(from: file))
        #expect(info.title == "The Test Book")
        #expect(info.authors == ["Ada Writer", "Bo Second"])
        #expect(info.language == "en")
        #expect(info.year == 2019)
        #expect(info.cover == png)
        #expect(info.coverExtension == "png")
    }

    @Test func aFileThatIsNotAZipGivesNil() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("info-\(UUID().uuidString).epub")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("not a zip at all, just text".utf8).write(to: file)
        #expect(EPUBInfo.read(from: file) == nil)
    }

    /// Real, deflated EPUBs: `COREADER_TEST_EPUB=/abs/path swift test --filter realEPUB`.
    @Test func realEPUB() throws {
        guard let path = ProcessInfo.processInfo.environment["COREADER_TEST_EPUB"] else { return }
        let info = try #require(EPUBInfo.read(from: URL(fileURLWithPath: path)))
        print("EPUBInfo:", info.title ?? "nil", info.authors, info.cover?.count ?? 0)
        #expect(info.title?.isEmpty == false)
    }
}
