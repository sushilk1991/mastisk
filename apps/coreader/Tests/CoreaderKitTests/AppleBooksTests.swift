#if os(macOS)
// Apple Books keeps its library only on the Mac.
import CryptoKit
import Foundation
import PDFKit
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

/// `coreader apple-books list|import`, as the daemon runs them.
@Suite struct AppleBooksCommandTests {
    private func run(_ fx: BooksFixture, library: LibraryStore, _ args: String...) async -> CoreaderCommand.Output {
        // The catalog and the folder name the same files here, so they must merge to one list.
        await CoreaderCommand(library: library).runAsync(["apple-books"] + args, appleBooksCatalog: fx.catalogDir, appleBooksFolder: fx.documents)
    }

    private func records(_ output: CoreaderCommand.Output) throws -> [[String: Any]] {
        try #require(JSONSerialization.jsonObject(with: Data(output.stdout.utf8)) as? [[String: Any]])
    }

    @Test func listsEPUBsAndPDFsAndMarksTheOnesAlreadyImported() async throws {
        let fx = try BooksFixture()
        let library = LibraryStore(root: fx.temp.url.appendingPathComponent("Coreader"))

        var listing = try records(await run(fx, library: library, "list", "--json"))
        // Sorted by title: "A Paper", then "Moby-Dick".
        #expect(listing.map { $0["id"] as? String } == ["A2", "A1"])
        #expect(listing[1]["title"] as? String == "Moby-Dick")
        #expect(listing[1]["author"] as? String == "Herman Melville")
        #expect(listing[1]["format"] as? String == "epub")
        #expect(listing[1]["size"] as? Int == 4200)
        #expect(listing[0]["author"] as? String == "Ada Lovelace, Alan Turing")
        #expect(listing.allSatisfy { $0["imported"] as? Bool == false })

        let imported = await run(fx, library: library, "import", "A1", "--json")
        listing = try records(await run(fx, library: library, "list", "--json"))
        #expect(listing.map { $0["imported"] as? Bool } == [false, true])
        #expect(listing[1]["bookId"] as? String == (try records(imported))[0]["bookId"] as? String)
        #expect(try await run(fx, library: library, "list").stdout.contains("A1\tepub\t4200\timported\tMoby-Dick\tHerman Melville\n"))
    }

    @Test func importsIntoTheGivenLibraryAndLeavesBooksAlone() async throws {
        let fx = try BooksFixture()
        let configured = LibraryStore(root: fx.temp.url.appendingPathComponent("Configured"))
        let chosen = fx.temp.url.appendingPathComponent("Chosen")
        let before = try fx.fingerprint()

        let first = await run(fx, library: configured, "import", "A1", "A2", "--library", chosen.path, "--json")
        #expect(first.exitCode == 0)
        let rows = try records(first)
        #expect(rows.map { $0["status"] as? String } == ["imported", "imported"])
        #expect(rows[0]["title"] as? String == "Moby-Dick")
        #expect(try LibraryStore(root: chosen).allBooks().count == 2)
        #expect(try configured.allBooks().isEmpty)

        let again = try records(await run(fx, library: configured, "import", "A1", "--library", chosen.path, "--json"))
        #expect(again[0]["status"] as? String == "exists")
        #expect(again[0]["bookId"] as? String == rows[0]["bookId"] as? String)
        #expect(try LibraryStore(root: chosen).allBooks().count == 2)
        #expect(try fx.fingerprint() == before)
    }

    @Test func aFailedBookDoesNotStopTheOthersAndSetsTheExitCode() async throws {
        let fx = try BooksFixture()
        let library = LibraryStore(root: fx.temp.url.appendingPathComponent("Coreader"))
        try Data("<sinf/>".utf8).write(to: fx.epubDir.appendingPathComponent("META-INF/sinf.xml"))

        let out = await run(fx, library: library, "import", "A1", "nope", "A2", "--json")
        #expect(out.exitCode == 1)
        let rows = try records(out)
        #expect(rows.map { $0["status"] as? String } == ["failed", "failed", "imported"])
        #expect((rows[0]["error"] as? String)?.contains("copy-protected") == true)
        #expect(rows[1]["error"] as? String == "No book with this id in Apple Books.")
        #expect(rows[1]["title"] == nil)
        #expect(try library.allBooks().map(\.book.title) == ["A Paper"])
    }

    @Test func misuseAndAMissingLibraryAreErrorsNotJSON() async throws {
        let fx = try BooksFixture()
        let library = LibraryStore(root: fx.temp.url.appendingPathComponent("Coreader"))

        let none = await run(fx, library: library, "import")
        #expect(none.exitCode == 2)
        #expect(await run(fx, library: library, "sync").exitCode == 2)
        #expect(await run(fx, library: library, "list", "--bogus").exitCode == 2)

        let empty = fx.temp.url.appendingPathComponent("nothing")
        let missing = await CoreaderCommand(library: library).runAsync(["apple-books", "list", "--json"], appleBooksCatalog: empty, appleBooksFolder: empty)
        #expect(missing.exitCode == 1)
        #expect(missing.stdout.isEmpty)
        #expect(missing.stderr.contains("Apple Books has no library on this Mac."))
    }

    @Test func helpIsAvailableThroughTheSyncEntryPointToo() async throws {
        let library = LibraryStore(root: TempDirectory().url)
        for output in [CoreaderCommand(library: library).run(["apple-books", "--help"]),
                       await CoreaderCommand(library: library).runAsync(["apple-books", "--help"])] {
            #expect(output.exitCode == 0)
            #expect(output.stdout.contains("coreader apple-books import"))
        }
        #expect(CoreaderCommand(library: library).run([]).stdout.contains("apple-books"))
    }
}

/// The iCloud Books folder as a source: no catalog database, metadata from the files.
@Suite struct AppleBooksFolderTests {
    private func opf(title: String, creators: [String], date: String = "1851-10-18") -> String {
        """
        <?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
        <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">x</dc:identifier><dc:title>\(title)</dc:title>
        \(creators.map { "<dc:creator>\($0)</dc:creator>" }.joined())<dc:language>en</dc:language><dc:date>\(date)</dc:date></metadata>
        <manifest/><spine/></package>
        """
    }

    /// Writes an EPUB package folder whose OPF is `opfText`.
    private func epubFolder(_ url: URL, opf opfText: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.appendingPathComponent("META-INF"), withIntermediateDirectories: true)
        try fm.createDirectory(at: url.appendingPathComponent("OEBPS"), withIntermediateDirectories: true)
        try Data("""
            <?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
            <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
            """.utf8).write(to: url.appendingPathComponent("META-INF/container.xml"))
        try Data(opfText.utf8).write(to: url.appendingPathComponent("OEBPS/content.opf"))
        try Data("application/epub+zip".utf8).write(to: url.appendingPathComponent("mimetype"))
    }

    private func zipped(_ folder: URL, to file: URL) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        p.arguments = ["-qrX", file.path, "."]
        p.currentDirectoryURL = folder
        try p.run()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
    }

    private func pdf(_ url: URL, title: String?, author: String?) throws {
        let document = PDFDocument()
        document.insert(PDFPage(), at: 0)
        var attributes: [AnyHashable: Any] = [:]
        if let title { attributes[PDFDocumentAttribute.titleAttribute] = title }
        if let author { attributes[PDFDocumentAttribute.authorAttribute] = author }
        document.documentAttributes = attributes
        #expect(document.write(to: url))
    }

    @Test func listsEPUBFoldersEPUBFilesAndPDFsWithTheirOwnMetadata() async throws {
        let temp = TempDirectory()
        let folder = temp.url.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try epubFolder(folder.appendingPathComponent("moby.epub"), opf: opf(title: "Moby-Dick", creators: ["Herman Melville"]))
        let staged = temp.url.appendingPathComponent("staged")
        try epubFolder(staged, opf: opf(title: "Dune", creators: ["Frank Herbert", "UnknownAuthor"], date: "1965"))
        try zipped(staged, to: folder.appendingPathComponent("dune-file.epub"))
        try pdf(folder.appendingPathComponent("attention.pdf"), title: "Attention Is All You Need", author: "Vaswani; Shazeer")
        try pdf(folder.appendingPathComponent("plain.pdf"), title: nil, author: nil)
        try epubFolder(folder.appendingPathComponent("No Title.epub"), opf: "<package/>")
        // Not books, or not shown.
        try Data("x".utf8).write(to: folder.appendingPathComponent("notes.txt"))
        try Data("x".utf8).write(to: folder.appendingPathComponent(".hidden.pdf"))
        try Data("x".utf8).write(to: folder.appendingPathComponent(".DS_Store"))
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Series"), withIntermediateDirectories: true)
        try pdf(folder.appendingPathComponent("Series/part-one.pdf"), title: "Part One", author: nil)
        let before = FolderState(folder)

        let books = try await AppleBooksSource.books(catalogDirectory: temp.url.appendingPathComponent("no-catalog"), folder: folder)

        #expect(books.map(\.title) == ["Attention Is All You Need", "Dune", "Moby-Dick", "No Title", "Part One", "plain"])
        let byTitle = Dictionary(uniqueKeysWithValues: books.map { ($0.title, $0) })
        #expect(byTitle["Moby-Dick"]?.authors == ["Herman Melville"] && byTitle["Moby-Dick"]?.year == 1851 && byTitle["Moby-Dick"]?.language == "en")
        #expect(byTitle["Moby-Dick"]?.format == .epub && (byTitle["Moby-Dick"]?.size ?? 0) > 0)
        #expect(byTitle["Dune"]?.authors == ["Frank Herbert"] && byTitle["Dune"]?.year == 1965)
        #expect(byTitle["Attention Is All You Need"]?.authors == ["Vaswani", "Shazeer"] && byTitle["Attention Is All You Need"]?.pageCount == 1)
        #expect(byTitle["plain"]?.authors == [] && byTitle["plain"]?.format == .pdf)
        #expect(books.allSatisfy { $0.downloaded && $0.fromFolder && $0.id.hasPrefix("f-") && $0.sourceURL == "icloud-books://\($0.id)" })
        #expect(Set(books.map(\.id)).count == 6)
        #expect(FolderState(folder) == before)

        // The id follows the path, not the file's contents or when it was listed.
        #expect(byTitle["Part One"]?.id == AppleBooksFolder.id(forRelativePath: "Series/part-one.pdf"))
        #expect(try await AppleBooksSource.books(catalogDirectory: temp.url, folder: folder).map(\.id) == books.map(\.id))
    }

    @Test func evictedBooksAreListedAsNotDownloadedAndImportWaitsThenFailsClearly() async throws {
        let temp = TempDirectory()
        let folder = temp.url.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("stub".utf8).write(to: folder.appendingPathComponent(".Far Away.epub.icloud"))
        try Data("stub".utf8).write(to: folder.appendingPathComponent(".Paper.pdf.icloud"))
        // The real file is there as well: the placeholder is stale and ignored.
        try pdf(folder.appendingPathComponent("Paper.pdf"), title: "Paper", author: nil)

        let books = try await AppleBooksSource.books(catalogDirectory: temp.url, folder: folder)
        #expect(books.map(\.title) == ["Far Away", "Paper"])
        #expect(books.map(\.downloaded) == [false, true])
        let far = books[0]
        #expect(far.path == folder.appendingPathComponent("Far Away.epub") && far.format == .epub && far.size == nil)

        let library = LibraryStore(root: temp.url.appendingPathComponent("Coreader"))
        await #expect(throws: AppleBooksError.notDownloaded("Far Away")) {
            try await AppleBooksImporter(library: library, downloadTimeout: .milliseconds(100)).importBook(far)
        }
        #expect(try library.allBooks().isEmpty)

        // iCloud delivers the file while the import waits.
        let real = far.path
        try await CloudDownload.ensureReadable(real, name: "Far Away", timeout: .seconds(2), poll: .milliseconds(5),
                                               fetch: { url in try? Data("%PDF".utf8).write(to: url) })
        #expect(FileManager.default.fileExists(atPath: real.path))
        // Nothing at all under that name: missing, not "in iCloud".
        await #expect(throws: AppleBooksError.missingFile("Gone")) {
            try await CloudDownload.ensureReadable(folder.appendingPathComponent("Gone.epub"), name: "Gone", timeout: .seconds(1))
        }
        #expect(AppleBooksFolder.isDownloaded(folder.appendingPathComponent("Nothing.pdf")))
    }

    @Test func theCatalogAndTheFolderMergeByPathWithoutDuplicates() async throws {
        let fx = try BooksFixture()
        // A book only the folder knows.
        try Data("%PDF-1.4\n%%EOF\n".utf8).write(to: fx.documents.appendingPathComponent("Extra.pdf"))
        let books = try await AppleBooksSource.books(catalogDirectory: fx.catalogDir, folder: fx.documents)
        #expect(books.map(\.title) == ["A Paper", "Extra", "Moby-Dick"])
        // Catalog entries keep their Books ids, so earlier imports are still recognised.
        #expect(books.filter { !$0.fromFolder }.map(\.id) == ["A2", "A1"])
        #expect(books.filter(\.fromFolder).map(\.title) == ["Extra"])

        // Without the folder the catalog stands alone; without either there is no library.
        let catalogOnly = try await AppleBooksSource.books(catalogDirectory: fx.catalogDir, folder: fx.temp.url.appendingPathComponent("none"))
        #expect(catalogOnly.map(\.id) == ["A2", "A1"])
        await #expect(throws: AppleBooksError.noLibrary) {
            try await AppleBooksSource.books(catalogDirectory: fx.temp.url.appendingPathComponent("a"), folder: fx.temp.url.appendingPathComponent("b"))
        }
    }

    @Test func aFolderBookImportsAndIsRecognisedAsImportedAfterwards() async throws {
        let temp = TempDirectory()
        let folder = temp.url.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try epubFolder(folder.appendingPathComponent("moby.epub"), opf: opf(title: "Moby-Dick", creators: ["Herman Melville"]))
        try Data("<html/>".utf8).write(to: folder.appendingPathComponent("moby.epub/OEBPS/c1.xhtml"))
        let library = LibraryStore(root: temp.url.appendingPathComponent("Coreader"))
        let before = FolderState(folder)

        let list = await CoreaderCommand(library: library).runAsync(["apple-books", "list", "--json"], appleBooksCatalog: temp.url, appleBooksFolder: folder)
        let id = try #require((try JSONSerialization.jsonObject(with: Data(list.stdout.utf8)) as? [[String: Any]])?.first?["id"] as? String)
        let imported = await CoreaderCommand(library: library).runAsync(["apple-books", "import", id, "--json"], appleBooksCatalog: temp.url, appleBooksFolder: folder)
        #expect(imported.exitCode == 0 && imported.stdout.contains("\"imported\""))
        let entry = try #require(try library.allBooks().first)
        #expect(entry.book.title == "Moby-Dick" && entry.book.authors == ["Herman Melville"] && entry.book.sourceURL == "icloud-books://\(id)")

        let again = await CoreaderCommand(library: library).runAsync(["apple-books", "list", "--json"], appleBooksCatalog: temp.url, appleBooksFolder: folder)
        #expect(again.stdout.contains("\"imported\" : true"))
        #expect(FolderState(folder) == before)
    }
}

/// Names, sizes, modification times and bytes of everything under a folder.
private struct FolderState: Equatable {
    var entries: [String: String]
    init(_ root: URL) {
        var result: [String: String] = [:]
        let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: [])
        for case let url as URL in walker ?? NSEnumerator() {
            let attributes = (try? FileManager.default.attributesOfItem(atPath: url.path)) ?? [:]
            let isFile = (attributes[.type] as? FileAttributeType) == .typeRegular
            let digest = isFile ? ((try? Data(contentsOf: url)).map { CryptoKit.SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() } ?? "?") : "dir"
            result[url.path] = "\(digest) \((attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
        }
        entries = result
    }
}

#endif

#endif
