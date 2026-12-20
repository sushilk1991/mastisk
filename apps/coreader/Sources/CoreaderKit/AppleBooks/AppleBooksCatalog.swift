#if os(macOS)
// Apple Books keeps its library only on the Mac.
import Foundation
import SQLite3

public enum AppleBooksFormat: String, Sendable, Equatable {
    case epub, pdf

    public var label: String { rawValue.uppercased() }
}

/// One book in the Apple Books library, as its catalog describes it.
public struct AppleBooksEntry: Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var authors: [String]
    public var format: AppleBooksFormat
    /// An unpacked folder for an EPUB, a plain file for a PDF.
    public var path: URL
    public var size: Int64?
    /// 0...1
    public var progress: Double?
    public var year: Int?
    public var language: String?
    public var pageCount: Int?
    /// Plain text; Books stores the publisher's HTML.
    public var summary: String?
    /// False when iCloud holds only a placeholder, or the file's bytes are not on this Mac yet.
    public var downloaded: Bool = true
    /// Found in the iCloud Books folder, not in the catalog.
    public var fromFolder: Bool = false

    /// Apple Books' own link to the book. Stored on the imported book, it is what tells a
    /// later import that this book is already here, and "Open Source Page" opens it in Books.
    /// A book known only from the iCloud folder has no Books link, so its id stands in.
    public var sourceURL: String { fromFolder ? "icloud-books://\(id)" : "ibooks://assetid/\(id)" }
}

public enum AppleBooksError: Error, LocalizedError, Equatable {
    case noLibrary
    case unreadable(String)
    case missingFile(String)
    case notDownloaded(String)
    case copyProtected(String)
    case notAnEPUB(String)
    case packingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noLibrary:
            "Apple Books has no library on this Mac."
        case .unreadable(let detail):
            "Could not read the Apple Books library. If macOS asked to let Coreader access data from other apps, allow it in System Settings > Privacy & Security. \(detail)"
        case .missingFile(let name):
            "“\(name)” is not where Apple Books says it is."
        case .notDownloaded(let name):
            "“\(name)” is in iCloud and could not be downloaded. Check your connection and try again."
        case .copyProtected(let name):
            "“\(name)” is copy-protected, so no other app can open it."
        case .notAnEPUB(let name):
            "“\(name)” is not a complete EPUB."
        case .packingFailed(let detail):
            "Could not package the book: \(detail)"
        }
    }
}

/// Reads the list of books from Apple Books' catalog database. Only ever works on a copy
/// of the database: the live one belongs to Books and is never opened, locked or touched.
public enum AppleBooksCatalog {
    /// `COREADER_APPLE_BOOKS` points at a stand-in folder, for driving the app without a Books library.
    public static var containerDocuments: URL {
        if let override = ProcessInfo.processInfo.environment["COREADER_APPLE_BOOKS"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers/com.apple.iBooksX/Data/Documents/BKLibrary", isDirectory: true)
    }

    /// `BKLibrary-1-<n>.sqlite` in Books' container; the most recently changed if several.
    public static func locateDatabase(in directory: URL = containerDocuments) throws -> URL {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        } catch let error as NSError where error.code == NSFileReadNoSuchFileError {
            throw AppleBooksError.noLibrary
        } catch {
            throw AppleBooksError.unreadable(error.localizedDescription)
        }
        let databases = names.filter { $0.hasPrefix("BKLibrary-1-") && $0.hasSuffix(".sqlite") }.map { directory.appendingPathComponent($0) }
        func modified(_ url: URL) -> Date { (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast }
        guard let newest = databases.max(by: { modified($0) < modified($1) }) else { throw AppleBooksError.noLibrary }
        return newest
    }

    /// EPUBs and PDFs that are not hidden, not samples, and have a file on this Mac's side
    /// of iCloud, sorted by title.
    public static func books(inDatabaseAt database: URL) throws -> [AppleBooksEntry] {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent("coreader-applebooks-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: scratch) }
        do {
            try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
            // The -wal holds the newest rows; the -shm is rebuilt, but copying it saves the work.
            for suffix in ["", "-wal", "-shm"] {
                let source = URL(fileURLWithPath: database.path + suffix)
                if fm.fileExists(atPath: source.path) {
                    try fm.copyItem(at: source, to: scratch.appendingPathComponent(database.lastPathComponent + suffix))
                }
            }
        } catch {
            throw AppleBooksError.unreadable(error.localizedDescription)
        }
        return try query(scratch.appendingPathComponent(database.lastPathComponent))
    }

    private static func query(_ copy: URL) throws -> [AppleBooksEntry] {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(copy.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db = handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "sqlite open failed"
            sqlite3_close(handle)
            throw AppleBooksError.unreadable(message)
        }
        defer { sqlite3_close(db) }

        // Columns Books has added or dropped over the years read as NULL instead of failing.
        let present = try columns(of: "ZBKLIBRARYASSET", in: db)
        for required in ["ZASSETID", "ZTITLE", "ZPATH", "ZCONTENTTYPE"] where !present.contains(required) {
            throw AppleBooksError.unreadable("The catalog has no \(required) column.")
        }
        func column(_ name: String) -> String { present.contains(name) ? name : "NULL" }
        let sql = """
            SELECT ZASSETID, ZTITLE, \(column("ZAUTHOR")), ZPATH, ZCONTENTTYPE, \(column("ZFILESIZE")),
                   \(column("ZREADINGPROGRESS")), \(column("ZYEAR")), \(column("ZLANGUAGE")), \(column("ZPAGECOUNT")),
                   \(column("ZBOOKDESCRIPTION"))
            FROM ZBKLIBRARYASSET
            WHERE ZCONTENTTYPE IN (1, 3)
              AND COALESCE(\(column("ZISHIDDEN")), 0) = 0 AND COALESCE(\(column("ZISSAMPLE")), 0) = 0
              AND ZASSETID IS NOT NULL AND ZPATH IS NOT NULL AND ZPATH != ''
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let stmt = statement else {
            throw AppleBooksError.unreadable(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        func text(_ i: Int32) -> String? {
            sqlite3_column_type(stmt, i) == SQLITE_NULL ? nil : sqlite3_column_text(stmt, i).map { String(cString: $0) }
        }
        func number(_ i: Int32) -> Int64? {
            sqlite3_column_type(stmt, i) == SQLITE_NULL ? nil : sqlite3_column_int64(stmt, i)
        }

        var books: [AppleBooksEntry] = []
        while true {
            let step = sqlite3_step(stmt)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { throw AppleBooksError.unreadable(String(cString: sqlite3_errmsg(db))) }
            guard let id = text(0), let path = text(3), let format = number(4).flatMap({ $0 == 1 ? AppleBooksFormat.epub : $0 == 3 ? .pdf : nil }) else { continue }
            let title = (text(1) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let authors = cleanAuthors(text(2) ?? "")
            let url = URL(fileURLWithPath: path)
            books.append(AppleBooksEntry(
                id: id,
                title: title.isEmpty ? url.deletingPathExtension().lastPathComponent : title,
                authors: authors,
                format: format,
                path: url,
                size: number(5).flatMap { $0 > 0 ? $0 : nil },
                progress: sqlite3_column_type(stmt, 6) == SQLITE_NULL ? nil : min(1, max(0, sqlite3_column_double(stmt, 6))),
                year: number(7).flatMap { (1000...2999).contains($0) ? Int($0) : nil },
                language: text(8)?.nonEmpty,
                pageCount: number(9).flatMap { $0 > 0 ? Int($0) : nil },
                summary: text(10).map(PlainText.from)?.nonEmpty
            ))
        }
        return books.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// Books' author field is free text: names joined by "&" or ";", sometimes with a
    /// publisher's numeric id, "UnknownAuthor" or stray control bytes in place of a name.
    /// Only real names are kept; a book with none shows no author.
    public static func cleanAuthors(_ raw: String) -> [String] {
        raw.split(whereSeparator: { $0 == "&" || $0 == ";" }).compactMap { part in
            let kept = String.UnicodeScalarView(part.unicodeScalars.map { $0.properties.isWhitespace ? " " : $0 }.filter { scalar in
                switch scalar.properties.generalCategory {
                case .control, .privateUse, .surrogate, .unassigned: false
                default: scalar != "\u{FFFD}"
                }
            })
            let name = String(kept).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard name.contains(where: \.isLetter) else { return nil }
            guard !["unknown", "unknownauthor"].contains(name.lowercased().filter { !$0.isWhitespace }) else { return nil }
            return name
        }
    }

    private static func columns(of table: String, in db: OpaquePointer) throws -> Set<String> {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(\(table))", -1, &statement, nil) == SQLITE_OK, let stmt = statement else {
            throw AppleBooksError.unreadable(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        var names = Set<String>()
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let name = sqlite3_column_text(stmt, 1) { names.insert(String(cString: name)) }
        }
        guard !names.isEmpty else { throw AppleBooksError.unreadable("The catalog has no \(table) table.") }
        return names
    }
}

#endif
