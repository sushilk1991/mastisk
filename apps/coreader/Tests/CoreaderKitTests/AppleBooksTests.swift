#if os(macOS)
// Apple Books keeps its library only on the Mac.
import CryptoKit
import Foundation
import SQLite3
import Testing
@testable import CoreaderKit

#if os(macOS)

/// A stand-in for Apple Books' folders: a catalog database in WAL mode (as Books keeps it),
/// an unpacked EPUB folder and a PDF.
private final class BooksFixture {
    let temp = TempDirectory()
    var documents: URL { temp.url.appendingPathComponent("iCloud~com~apple~iBooks/Documents", isDirectory: true) }
    var catalogDir: URL { temp.url.appendingPathComponent("BKLibrary", isDirectory: true) }
    var database: URL { catalogDir.appendingPathComponent("BKLibrary-1-test.sqlite") }
    var epubDir: URL { documents.appendingPathComponent("Moby Dick.epub", isDirectory: true) }
    var pdf: URL { documents.appendingPathComponent("Paper.pdf") }
    private var db: OpaquePointer?

    init() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: catalogDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: epubDir.appendingPathComponent("META-INF"), withIntermediateDirectories: true)
        try fm.createDirectory(at: epubDir.appendingPathComponent("OEBPS/text"), withIntermediateDirectories: true)
        try Data("application/epub+zip".utf8).write(to: epubDir.appendingPathComponent("mimetype"))
        try Data("""
            <?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
            <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
            """.utf8).write(to: epubDir.appendingPathComponent("META-INF/container.xml"))
        try Data("""
            <?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
            <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">moby</dc:identifier><dc:title>Moby-Dick</dc:title></metadata>
            <manifest><item id="c1" href="text/c1.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="c1"/></spine></package>
            """.utf8).write(to: epubDir.appendingPathComponent("OEBPS/content.opf"))
        try Data(("<html><body><p>Call me Ishmael. " + String(repeating: "Some years ago. ", count: 200) + "</p></body></html>").utf8)
            .write(to: epubDir.appendingPathComponent("OEBPS/text/c1.xhtml"))
        try Data("%PDF-1.4\n1 0 obj<</Type/Catalog>>endobj\ntrailer<</Root 1 0 R>>\n%%EOF\n".utf8).write(to: pdf)

        #expect(sqlite3_open(database.path, &db) == SQLITE_OK)
        try exec("PRAGMA journal_mode=WAL")
        // Without this, closing the connection checkpoints the -wal away; Books keeps it open.
        try exec("PRAGMA wal_autocheckpoint=0")
        try exec("""
            CREATE TABLE ZBKLIBRARYASSET (Z_PK INTEGER PRIMARY KEY, ZASSETID TEXT, ZTITLE TEXT, ZAUTHOR TEXT, ZPATH TEXT,
              ZCONTENTTYPE INTEGER, ZFILESIZE INTEGER, ZREADINGPROGRESS REAL, ZBOOKDESCRIPTION TEXT, ZGENRE TEXT, ZYEAR INTEGER,
              ZLANGUAGE TEXT, ZPAGECOUNT INTEGER, ZISHIDDEN INTEGER, ZISSAMPLE INTEGER, ZLASTOPENDATE REAL)
            """)
        try row("A1", "Moby-Dick", "Herman Melville", epubDir.path, 1, 4200, 0.4)
        try row("A2", "A Paper", "Ada Lovelace & Alan Turing", pdf.path, 3, 1000, nil, year: 1843, pages: 12)
        try row("H1", "Hidden Book", "X", epubDir.path, 1, 1, 0, hidden: 1)
        try row("S1", "Sample Book", "X", epubDir.path, 1, 1, 0, sample: 1)
        try row("M1", "An Audiobook", "X", "/nowhere.m4b", 6, 1, 0)
        try row("N1", "Not Downloaded", "X", nil, 1, 1, 0)
    }

    deinit { sqlite3_close(db) }

    func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw AppleBooksError.unreadable(String(cString: sqlite3_errmsg(db))) }
    }

    private func row(_ id: String, _ title: String, _ author: String, _ path: String?, _ type: Int, _ size: Int, _ progress: Double?,
                     year: Int? = nil, pages: Int? = nil, hidden: Int? = nil, sample: Int? = nil) throws {
        func q(_ s: String?) -> String { s.map { "'" + $0.replacingOccurrences(of: "'", with: "''") + "'" } ?? "NULL" }
        func n<T>(_ v: T?) -> String { v.map { "\($0)" } ?? "NULL" }
        try exec("""
            INSERT INTO ZBKLIBRARYASSET (ZASSETID, ZTITLE, ZAUTHOR, ZPATH, ZCONTENTTYPE, ZFILESIZE, ZREADINGPROGRESS, ZYEAR, ZPAGECOUNT, ZISHIDDEN, ZISSAMPLE)
            VALUES (\(q(id)), \(q(title)), \(q(author)), \(q(path)), \(type), \(size), \(n(progress)), \(n(year)), \(n(pages)), \(n(hidden)), \(n(sample)))
            """)
    }

    func entry(_ id: String) throws -> AppleBooksEntry {
        try #require(try AppleBooksCatalog.books(inDatabaseAt: database).first { $0.id == id })
    }

    /// Content hash and modification time of everything Apple Books owns in the fixture.
    func fingerprint() throws -> [String: String] {
        var result: [String: String] = [:]
        for root in [documents, catalogDir] {
            let walker = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]))
            for case let url as URL in walker {
                let isFile = (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
                let mtime = (try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
                let digest = isFile ? CryptoKit.SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined() : "dir"
                result[url.path] = "\(digest) \(mtime)"
            }
        }
        return result
    }
}

private func unzip(_ arguments: [String]) throws -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
    p.arguments = arguments
    let out = Pipe()
    p.standardOutput = out
    try p.run()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var value: Bool { lock.withLock { flag } }
    func set() { lock.withLock { flag = true } }
}

@Suite struct AppleBooksTests {
    @Test func catalogListsEpubsAndPDFsButNotHiddenSamplesOrOtherKinds() throws {
        let fx = try BooksFixture()
        let before = try fx.fingerprint()
        let books = try AppleBooksCatalog.books(inDatabaseAt: fx.database)

        // Rows sit in the -wal and were never checkpointed: the copy must include them.
        #expect(books.map(\.id) == ["A2", "A1"])
        let moby = try #require(books.first { $0.id == "A1" })
        #expect(moby.title == "Moby-Dick")
        #expect(moby.authors == ["Herman Melville"])
        #expect(moby.format == .epub)
        #expect(moby.path == fx.epubDir)
        #expect(moby.size == 4200)
        #expect(moby.progress == 0.4)
        let paper = try #require(books.first { $0.id == "A2" })
        #expect(paper.authors == ["Ada Lovelace", "Alan Turing"])
        #expect(paper.format == .pdf)
        #expect(paper.year == 1843 && paper.pageCount == 12)
        #expect(paper.progress == nil)
        // The live catalog and every book file are untouched.
        #expect(try fx.fingerprint() == before)
    }

    @Test func cleansAuthorNames() {
        let clean = AppleBooksCatalog.cleanAuthors
        #expect(clean("Herman Melville") == ["Herman Melville"])
        #expect(clean("Ada Lovelace & Alan Turing; Grace Hopper") == ["Ada Lovelace", "Alan Turing", "Grace Hopper"])
        // Publisher ids and placeholders are not names.
        #expect(clean("0014813").isEmpty)
        #expect(clean("12-34 / 56.").isEmpty)
        #expect(clean("UnknownAuthor").isEmpty && clean("Unknown Author").isEmpty && clean("unknown").isEmpty && clean("UNKNOWN AUTHOR").isEmpty)
        #expect(clean("").isEmpty && clean(" & ; ").isEmpty)
        // Control, replacement and private-use characters go; the name around them stays.
        #expect(clean("\u{1}\u{FFFD}UnknownAuthor").isEmpty)
        #expect(clean("Oscar\u{0}\u{E000} Levin\u{FFFD}") == ["Oscar Levin"])
        #expect(clean("Eli\tMaor") == ["Eli Maor"])
        #expect(clean("Unknown & Eli Maor & 0007855") == ["Eli Maor"])
        #expect(clean("宮崎 駿") == ["宮崎 駿"])
    }

    @Test func catalogAndImportCarryCleanAuthorsAndAPlainSummary() async throws {
        let fx = try BooksFixture()
        try fx.exec("""
            UPDATE ZBKLIBRARYASSET SET ZAUTHOR = '0014813 & \u{FFFD}UnknownAuthor',
              ZBOOKDESCRIPTION = '<p>Tiny Changes, Remarkable Results</p><p>No matter your goals&#8212;every day.</p>' WHERE ZASSETID = 'A1'
            """)
        let moby = try fx.entry("A1")
        #expect(moby.authors.isEmpty)
        #expect(moby.summary == "Tiny Changes, Remarkable Results\n\nNo matter your goals—every day.")
        #expect(try fx.entry("A2").summary == nil)

        let library = LibraryStore(root: fx.temp.url.appendingPathComponent("Coreader"))
        let book = try await AppleBooksImporter(library: library).importBook(moby).entry.book
        #expect(book.authors.isEmpty)
        #expect(book.summary == moby.summary)
    }

    @Test func locatesTheCatalogInBooksFolder() throws {
        let fx = try BooksFixture()
        #expect(try AppleBooksCatalog.locateDatabase(in: fx.catalogDir) == fx.database)
        #expect(throws: AppleBooksError.noLibrary) { try AppleBooksCatalog.locateDatabase(in: fx.temp.url.appendingPathComponent("none")) }
    }

    @Test func packedEPUBStartsWithAStoredMimetypeAndContainsTheBook() async throws {
        let fx = try BooksFixture()
        let out = fx.temp.url.appendingPathComponent("packed/Moby.epub")
        try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        try await EPUBPacker.pack(directory: fx.epubDir, to: out, name: "Moby-Dick")

        // First local file header, per the zip spec: signature, method at 8, extra length at 28, name at 30.
        let bytes = [UInt8](try Data(contentsOf: out))
        #expect(Array(bytes[0..<4]) == [0x50, 0x4B, 0x03, 0x04])
        #expect(UInt16(bytes[8]) | UInt16(bytes[9]) << 8 == 0, "mimetype is stored, not deflated")
        #expect(UInt16(bytes[28]) | UInt16(bytes[29]) << 8 == 0, "mimetype has no extra field")
        let nameLength = Int(UInt16(bytes[26]) | UInt16(bytes[27]) << 8)
        #expect(String(decoding: bytes[30..<30 + nameLength], as: UTF8.self) == "mimetype")
        #expect(String(decoding: bytes[30 + nameLength..<30 + nameLength + 20], as: UTF8.self) == "application/epub+zip")

        let listing = try unzip(["-v", out.path])
        let lines = listing.components(separatedBy: "\n")
        func line(_ name: String) -> String { lines.first { $0.hasSuffix(" " + name) } ?? "" }
        #expect(line("mimetype").contains("Stored"))
        for name in ["META-INF/container.xml", "OEBPS/content.opf", "OEBPS/text/c1.xhtml"] {
            #expect(line(name).contains("Defl"), "\(name) is in the archive, deflated")
        }
        #expect(lines.filter { $0.hasSuffix("mimetype") }.count == 1)
        #expect(try unzip(["-p", out.path, "OEBPS/content.opf"]).contains("Moby-Dick"))
        #expect(try unzip(["-tq", out.path]).contains("No errors"))
    }

    @Test func importsAnEPUBFolderWithTheCatalogTitleAndLeavesBooksFilesAlone() async throws {
        let fx = try BooksFixture()
        let library = LibraryStore(root: fx.temp.url.appendingPathComponent("Coreader"))
        let before = try fx.fingerprint()

        let result = try await AppleBooksImporter(library: library).importBook(try fx.entry("A1"))

        #expect(!result.isDuplicate)
        #expect(result.entry.book.title == "Moby-Dick")
        #expect(result.entry.book.authors == ["Herman Melville"])
        #expect(result.entry.book.format == .epub)
        #expect(result.entry.book.sourceURL == "ibooks://assetid/A1")
        #expect(result.entry.fileURL.pathExtension == "epub")
        #expect(try unzip(["-p", result.entry.fileURL.path, "mimetype"]) == "application/epub+zip")
        #expect(try library.allBooks().count == 1)
        // Books' folders: same names, same bytes, same modification times.
        #expect(try fx.fingerprint() == before)
    }

    @Test func importsAPDFAsIs() async throws {
        let fx = try BooksFixture()
        let library = LibraryStore(root: fx.temp.url.appendingPathComponent("Coreader"))
        let result = try await AppleBooksImporter(library: library).importBook(try fx.entry("A2"))
        #expect(result.entry.book.title == "A Paper")
        #expect(result.entry.book.format == .pdf)
        #expect(result.entry.book.authors == ["Ada Lovelace", "Alan Turing"])
        #expect(try Data(contentsOf: result.entry.fileURL) == Data(contentsOf: fx.pdf))
    }

    @Test func importingAgainIsReportedAsADuplicate() async throws {
        let fx = try BooksFixture()
        let library = LibraryStore(root: fx.temp.url.appendingPathComponent("Coreader"))
        let importer = AppleBooksImporter(library: library)
        let moby = try fx.entry("A1")
        let first = try await importer.importBook(moby)
        let again = try await importer.importBook(moby)
        #expect(again.isDuplicate)
        #expect(again.entry.id == first.entry.id)
        #expect(importer.existingEntry(for: moby)?.id == first.entry.id)
        #expect(try library.allBooks().count == 1)

        // The same folder under another Books id is caught by the library's own content hash.
        var twin = moby
        twin.id = "A1-twin"
        let viaHash = try await importer.importBook(twin)
        #expect(viaHash.isDuplicate)
        #expect(viaHash.entry.id == first.entry.id)
        #expect(try library.allBooks().count == 1)
    }

    @Test func refusesCopyProtectedAndIncompleteFolders() async throws {
        let fx = try BooksFixture()
        let library = LibraryStore(root: fx.temp.url.appendingPathComponent("Coreader"))
        let importer = AppleBooksImporter(library: library)
        let moby = try fx.entry("A1")
        let sinf = fx.epubDir.appendingPathComponent("META-INF/sinf.xml")
        try Data("<sinf/>".utf8).write(to: sinf)
        await #expect(throws: AppleBooksError.copyProtected("Moby-Dick")) { try await importer.importBook(moby) }
        try FileManager.default.removeItem(at: sinf)
        try FileManager.default.removeItem(at: fx.epubDir.appendingPathComponent("META-INF/container.xml"))
        await #expect(throws: AppleBooksError.notAnEPUB("Moby-Dick")) { try await importer.importBook(moby) }
        #expect(try library.allBooks().isEmpty)
    }

    @Test func waitsForAnEvictedBookThenGivesUpWithAClearError() async throws {
        let fx = try BooksFixture()
        // Reads fail until the download has been asked for.
        let fetched = LockedFlag()
        try await CloudDownload.ensureReadable(fx.pdf, name: "Paper", timeout: .seconds(2), poll: .milliseconds(5),
                                               isReadable: { _ in fetched.value }, fetch: { _ in fetched.set() })
        #expect(fetched.value)

        await #expect(throws: AppleBooksError.notDownloaded("Paper")) {
            try await CloudDownload.ensureReadable(fx.pdf, name: "Paper", timeout: .milliseconds(60), poll: .milliseconds(10),
                                                   isReadable: { _ in false }, fetch: { _ in })
        }
        await #expect(throws: AppleBooksError.missingFile("Gone")) {
            try await CloudDownload.ensureReadable(fx.documents.appendingPathComponent("Gone.pdf"), name: "Gone", timeout: .seconds(1))
        }
        #expect(CloudDownload.isReadable(fx.epubDir))
        #expect(CloudDownload.isReadable(fx.pdf))
    }
}

#endif

#endif
