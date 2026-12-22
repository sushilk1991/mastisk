#if os(macOS)
// Apple Books keeps its library only on the Mac.
import Foundation

// Packing and iCloud downloads run local tools, which only a Mac can do.
#if os(macOS)

/// Copies one Apple Books book into the Coreader library through `LibraryStore`, the same
/// path as any other import. Books' own files are only ever read.
public struct AppleBooksImporter: Sendable {
    public var library: LibraryStore
    /// How long to wait for iCloud to deliver a book that was evicted from this Mac.
    public var downloadTimeout: Duration

    public init(library: LibraryStore, downloadTimeout: Duration = .seconds(180)) {
        self.library = library
        self.downloadTimeout = downloadTimeout
    }

    /// The book already in the library for this Apple Books entry, if an earlier import of it is there.
    public func existingEntry(for book: AppleBooksEntry) -> BookEntry? {
        ((try? library.allBooks()) ?? []).first { $0.book.sourceURL == book.sourceURL }
    }

    public func importBook(_ book: AppleBooksEntry) async throws -> LibraryStore.ImportResult {
        // Before any download or packing: a book imported earlier is known by its Books id.
        if let existing = existingEntry(for: book) { return .init(entry: existing, isDuplicate: true) }

        try await CloudDownload.ensureReadable(book.path, name: book.title, timeout: downloadTimeout)

        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("coreader-applebooks-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        var isDirectory: ObjCBool = false
        FileManager.default.fileExists(atPath: book.path.path, isDirectory: &isDirectory)
        let file: URL
        if isDirectory.boolValue {
            file = scratch.appendingPathComponent(book.path.deletingPathExtension().lastPathComponent + ".epub")
            try await EPUBPacker.pack(directory: book.path, to: file, name: book.title)
        } else {
            file = book.path
        }

        let metadata = ImportMetadata(title: book.title, authors: book.authors, summary: book.summary, year: book.year, language: book.language,
                                      pageCount: book.pageCount, sourceURL: book.sourceURL)
        return try library.importFileReportingDuplicate(at: file, metadata: metadata)
    }
}

/// Zips an unpacked EPUB folder into an `.epub` file, as the OCF spec asks: `mimetype`
/// first and stored uncompressed, everything else deflated.
enum EPUBPacker {
    static func pack(directory: URL, to output: URL, name: String) async throws {
        let fm = FileManager.default
        func exists(_ path: String) -> Bool { fm.fileExists(atPath: directory.appendingPathComponent(path).path) }
        guard exists("META-INF/container.xml") else { throw AppleBooksError.notAnEPUB(name) }
        // FairPlay books keep their keys here; packed, they would open as scrambled text.
        if exists("META-INF/sinf.xml") || exists("META-INF/rights.xml") { throw AppleBooksError.copyProtected(name) }

        // The mimetype entry is written from a file of our own, so it is right whatever the folder holds.
        let staging = output.deletingLastPathComponent().appendingPathComponent("mimetype-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        let mimetype = staging.appendingPathComponent("mimetype")
        try Data("application/epub+zip".utf8).write(to: mimetype)
        // Zip stores each file's modified time (to 2 s), and this one is made fresh on every
        // pack: left alone, packing the same folder twice across a tick gives different bytes,
        // so the library's content hash would not see the second as a duplicate.
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 946_684_800)], ofItemAtPath: mimetype.path)

        try await zip(["-X0", output.path, "mimetype"], in: staging)
        try await zip(["-Xr9D", output.path, ".", "-x", "mimetype", "-x", "*.DS_Store"], in: directory)
    }

    private static func zip(_ arguments: [String], in directory: URL) async throws {
        let command = CoverCommand(executable: URL(fileURLWithPath: "/usr/bin/zip"), arguments: arguments,
                                   environment: ProcessInfo.processInfo.environment, workingDirectory: directory, timeout: 300)
        let result: CoverCommandResult
        do { result = try await CoverProcessRunner().run(command) } catch is CancellationError { throw CancellationError() } catch {
            throw AppleBooksError.packingFailed(error.localizedDescription)
        }
        guard result.status == 0, !result.timedOut else {
            throw AppleBooksError.packingFailed(result.timedOut ? "zip took too long." : "zip exited with \(result.status). \(result.output.suffix(300))")
        }
    }
}

/// iCloud may hold only a placeholder for a book. Reading one fails (EDEADLK), so it is
/// fetched with `brctl download` and polled until every file in it reads.
enum CloudDownload {
    static func ensureReadable(
        _ url: URL,
        name: String,
        timeout: Duration,
        poll: Duration = .milliseconds(500),
        isReadable: @Sendable (URL) -> Bool = CloudDownload.isReadable,
        fetch: @Sendable (URL) async -> Void = CloudDownload.brctlDownload
    ) async throws {
        // iCloud may show an evicted book as `.Name.epub.icloud` and nothing under its own name.
        let evicted = !FileManager.default.fileExists(atPath: url.path) && FileManager.default.fileExists(atPath: AppleBooksFolder.placeholder(for: url).path)
        guard evicted || FileManager.default.fileExists(atPath: url.path) else { throw AppleBooksError.missingFile(name) }
        if !evicted, isReadable(url) { return }
        await fetch(url)
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: poll)
            if isReadable(URL(fileURLWithPath: url.path)) { return }
        }
        throw AppleBooksError.notDownloaded(name)
    }

    /// Whether the bytes are only in iCloud. Asked of the file's flags: reading to find out would
    /// make iCloud fetch it, and over a whole library, all of it.
    static func isInCloudOnly(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_flags & UInt32(SF_DATALESS) != 0
    }

    /// A file reads if its first byte does; a folder, if every file inside does. Never starts a download.
    static func isReadable(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard !isInCloudOnly(url), FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return false }
        guard isDirectory.boolValue else { return canRead(url) }
        var failed = false
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey], options: [], errorHandler: { _, _ in failed = true; return false }) else { return false }
        for case let child as URL in walker where (try? child.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
            if !canRead(child) { return false }
        }
        return !failed
    }

    private static func canRead(_ file: URL) -> Bool {
        guard !isInCloudOnly(file), let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 1)) != nil
    }

    @Sendable static func brctlDownload(_ url: URL) async {
        // Ask under the real name; a placeholder is asked for by its own name too.
        let placeholder = AppleBooksFolder.placeholder(for: url)
        let paths = FileManager.default.fileExists(atPath: url.path) ? [url.path] : [url.path, placeholder.path]
        for path in paths {
            let command = CoverCommand(executable: URL(fileURLWithPath: "/usr/bin/brctl"), arguments: ["download", path],
                                       environment: ProcessInfo.processInfo.environment,
                                       workingDirectory: FileManager.default.temporaryDirectory, timeout: 30)
            // Failure shows up as the timeout below, with a message the person can act on.
            _ = try? await CoverProcessRunner().run(command)
        }
    }
}

#endif

#endif
