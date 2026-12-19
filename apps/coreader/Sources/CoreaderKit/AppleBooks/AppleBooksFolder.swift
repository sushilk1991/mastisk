#if os(macOS)
// Apple Books keeps its library only on the Mac.
import CryptoKit
import Foundation
import PDFKit

/// The books Apple Books keeps in iCloud Drive (`iCloud~com~apple~iBooks/Documents`): EPUBs
/// (a file, or a package folder) and PDFs, read straight from the folder with no catalog.
/// The folder is only ever read.
public enum AppleBooksFolder {
    /// `COREADER_APPLE_BOOKS_ICLOUD` points at a stand-in folder, for driving Coreader without iCloud Books.
    public static var defaultFolder: URL {
        if let override = ProcessInfo.processInfo.environment["COREADER_APPLE_BOOKS_ICLOUD"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/iCloud~com~apple~iBooks/Documents", isDirectory: true)
    }

    /// Stable across runs and machines: a hash of the path relative to the folder, so the same
    /// file keeps its id after it is evicted and downloaded again.
    public static func id(forRelativePath path: String) -> String {
        "f-" + CryptoKit.SHA256.hash(data: Data(path.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// iCloud's stand-in for an evicted item: `Name.epub` becomes `.Name.epub.icloud`.
    static func placeholder(for url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent("." + url.lastPathComponent + ".icloud")
    }

    /// False when iCloud holds only a placeholder, or the bytes are not on disk (reads fail with
    /// EDEADLK). A path that is not there at all is not "in iCloud": the import reports it missing.
    static func isDownloaded(_ url: URL) -> Bool {
        if FileManager.default.fileExists(atPath: url.path) { return CloudDownload.isReadable(url) }
        return !FileManager.default.fileExists(atPath: placeholder(for: url).path)
    }

    /// Every EPUB and PDF in the folder, sorted by title. Evicted books are listed too, with
    /// `downloaded == false` and the file name as title (their metadata cannot be read).
    public static func books(in folder: URL = defaultFolder) throws -> [AppleBooksEntry] {
        var found: [AppleBooksEntry] = []
        try scan(folder, root: folder, depth: 0, into: &found)
        return found.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    private static func scan(_ directory: URL, root: URL, depth: Int, into found: inout [AppleBooksEntry]) throws {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        } catch let error as NSError {
            if depth > 0 { return }
            let posix = (error.userInfo[NSUnderlyingErrorKey] as? NSError).flatMap { $0.domain == NSPOSIXErrorDomain ? Int32($0.code) : nil }
            if error.code == NSFileReadNoSuchFileError || error.code == NSFileNoSuchFileError { throw AppleBooksError.noLibrary }
            if posix == EDEADLK {
                throw AppleBooksError.unreadable("The iCloud Books folder is not on this Mac yet. Turn on Books in iCloud Drive and give it a minute.")
            }
            throw AppleBooksError.unreadable(error.localizedDescription)
        }
        let present = Set(names)
        for name in names.sorted() {
            var real = name
            var evicted = false
            if name.hasPrefix("."), name.hasSuffix(".icloud"), name.count > 8 {
                real = String(name.dropFirst().dropLast(".icloud".count))
                if present.contains(real) { continue }
                evicted = true
            } else if name.hasPrefix(".") {
                continue
            }
            let url = directory.appendingPathComponent(real)
            let ext = url.pathExtension.lowercased()
            var isDirectory: ObjCBool = false
            if !evicted { FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) }
            let format: AppleBooksFormat
            switch ext {
            case "epub": format = .epub
            case "pdf" where !isDirectory.boolValue: format = .pdf
            default:
                if isDirectory.boolValue, depth < 3 { try scan(url, root: root, depth: depth + 1, into: &found) }
                continue
            }
            let relative = String(url.path.dropFirst(root.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let downloaded = !evicted && CloudDownload.isReadable(url)
            let meta = downloaded ? metadata(at: url, format: format) : Metadata()
            found.append(AppleBooksEntry(
                id: id(forRelativePath: relative),
                title: meta.title ?? url.deletingPathExtension().lastPathComponent,
                authors: meta.authors, format: format, path: url, size: downloaded ? size(of: url) : nil,
                progress: nil, year: meta.year, language: meta.language, pageCount: meta.pageCount, summary: nil,
                downloaded: downloaded, fromFolder: true))
        }
    }

    // MARK: Metadata

    struct Metadata: Equatable {
        var title: String?
        var authors: [String] = []
        var language: String?
        var year: Int?
        var pageCount: Int?
    }

    static func metadata(at url: URL, format: AppleBooksFormat) -> Metadata {
        switch format {
        case .epub: epubMetadata(at: url)
        case .pdf: pdfMetadata(at: url)
        }
    }

    static func pdfMetadata(at url: URL) -> Metadata {
        guard let document = PDFDocument(url: url) else { return Metadata() }
        let attributes = document.documentAttributes ?? [:]
        func text(_ key: PDFDocumentAttribute) -> String? {
            (attributes[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        }
        return Metadata(title: text(.titleAttribute), authors: text(.authorAttribute).map(AppleBooksCatalog.cleanAuthors) ?? [],
                        pageCount: document.pageCount > 0 ? document.pageCount : nil)
    }

    /// Title, authors, language and year from the package file (OPF) the EPUB's container names.
    static func epubMetadata(at url: URL) -> Metadata {
        var isDirectory: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        func read(_ entry: String) -> Data? {
            isDirectory.boolValue ? FileManager.default.contents(atPath: url.appendingPathComponent(entry).path) : unzipEntry(entry, in: url)
        }
        guard let container = read("META-INF/container.xml"), let opfPath = OPFReader.rootfilePath(in: container),
              let opf = read(opfPath) else { return Metadata() }
        let reader = OPFReader.parse(opf)
        return Metadata(title: reader.title?.nonEmpty, authors: reader.creators.flatMap(AppleBooksCatalog.cleanAuthors),
                        language: reader.language?.nonEmpty, year: reader.date.flatMap { Int($0.prefix(4)) }.flatMap { (1000...2999).contains($0) ? $0 : nil })
    }

    private static func unzipEntry(_ entry: String, in archive: URL) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-p", archive.path, entry]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 && !data.isEmpty ? data : nil
    }

    /// A file's size, or a folder's total.
    private static func size(of url: URL) -> Int64? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return nil }
        guard isDirectory.boolValue else {
            return (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? nil
        }
        var total: Int64 = 0
        let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey], options: [])
        for case let child as URL in walker ?? NSEnumerator() {
            total += Int64((try? child.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return total > 0 ? total : nil
    }
}

/// Reads the few Dublin Core fields Coreader shows from an EPUB's package file.
private final class OPFReader: NSObject, XMLParserDelegate {
    private static let dublinCore = "http://purl.org/dc/elements/1.1/"
    var title: String?
    var creators: [String] = []
    var language: String?
    var date: String?
    private var rootfile: String?
    private var current: String?
    private var text = ""

    static func rootfilePath(in container: Data) -> String? {
        let reader = OPFReader()
        reader.run(container)
        return reader.rootfile
    }

    static func parse(_ opf: Data) -> OPFReader {
        let reader = OPFReader()
        reader.run(opf)
        return reader
    }

    private func run(_ data: Data) {
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = self
        parser.parse()
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        if name == "rootfile", rootfile == nil { rootfile = attributes["full-path"] }
        current = namespaceURI == Self.dublinCore ? name : nil
        text = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { if current != nil { text += string } }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        defer { current = nil }
        guard let current, current == name else { return }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        switch name {
        case "title": if title == nil { title = value }
        case "creator": creators.append(value)
        case "language": if language == nil { language = value }
        case "date": if date == nil { date = value }
        default: break
        }
    }
}

/// Apple Books' two ways of knowing a book: its catalog database and the iCloud folder, merged
/// by file path so a book in both is listed once (under the catalog's id).
public enum AppleBooksSource {
    public static func books(
        catalogDirectory: URL = AppleBooksCatalog.containerDocuments,
        folder: URL = AppleBooksFolder.defaultFolder
    ) async throws -> [AppleBooksEntry] {
        var catalog: [AppleBooksEntry]?
        do {
            catalog = try AppleBooksCatalog.books(inDatabaseAt: try AppleBooksCatalog.locateDatabase(in: catalogDirectory))
        } catch AppleBooksError.noLibrary {
            catalog = nil
        }

        var fromFolder: [AppleBooksEntry]?
        var folderError: AppleBooksError?
        do {
            do {
                fromFolder = try AppleBooksFolder.books(in: folder)
            } catch AppleBooksError.unreadable where FileManager.default.fileExists(atPath: folder.path) {
                // A folder iCloud has not filled in yet: ask for it, then look again.
                await CloudDownload.brctlDownload(folder)
                try await Task.sleep(for: .seconds(4))
                fromFolder = try AppleBooksFolder.books(in: folder)
            }
        } catch let error as AppleBooksError {
            folderError = error
        }

        guard catalog != nil || fromFolder != nil else { throw folderError ?? AppleBooksError.noLibrary }
        var merged = (catalog ?? []).map { entry -> AppleBooksEntry in
            var entry = entry
            entry.downloaded = AppleBooksFolder.isDownloaded(entry.path)
            return entry
        }
        let known = Set(merged.map { $0.path.resolvingSymlinksInPath().path })
        merged += (fromFolder ?? []).filter { !known.contains($0.path.resolvingSymlinksInPath().path) }
        return merged.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
}

#endif
