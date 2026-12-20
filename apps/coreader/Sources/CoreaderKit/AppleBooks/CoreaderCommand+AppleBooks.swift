#if os(macOS)
// Apple Books keeps its library only on the Mac.
import Foundation

/// `coreader apple-books list|import`: what the Mastisk daemon runs on the Mac that has
/// Apple Books, so the phone can pick books to copy into the library. Same importer as the
/// Mac app; Books' own files are only read.
extension CoreaderCommand {
    /// A book in Apple Books as `list --json` prints it.
    struct AppleBooksListing: Encodable, Equatable {
        var id: String
        var title: String
        var author: String
        var format: String
        var size: Int64?
        /// An earlier import of this book is in the library.
        var imported: Bool
        /// False: the file is in iCloud and not on this Mac yet; an import fetches it.
        var downloaded: Bool
        /// That book's id in the library, when imported.
        var bookId: String?
    }

    /// One book's outcome from `import --json`. `status` is "imported", "exists" or "failed".
    struct AppleBooksImportRecord: Encodable, Equatable {
        var id: String
        var title: String?
        var status: String
        var bookId: String?
        var slug: String?
        var error: String?
    }

    /// `catalogDirectory` is Books' `BKLibrary` folder and `folder` its iCloud Documents folder; tests pass stand-ins.
    func runAppleBooks(_ args: [String], catalogDirectory: URL, folder: URL) async -> Output {
        var out = Output()
        do {
            try await appleBooks(args, catalogDirectory: catalogDirectory, folder: folder, &out)
        } catch let failure as Failure {
            out.stderr += "coreader: \(failure.message)\n"
            out.exitCode = failure.exitCode
        } catch {
            out.stderr += "coreader: \(error.localizedDescription)\n"
            out.exitCode = 1
        }
        return out
    }

    private func appleBooks(_ args: [String], catalogDirectory: URL, folder: URL, _ out: inout Output) async throws {
        guard let verb = args.first, ["list", "import"].contains(verb) else {
            throw Failure.usage(
                args.first.map { "Unknown apple-books command '\($0)'. Use list or import." } ?? "Which apple-books command? Use list or import.",
                command: "apple-books")
        }
        let parsed = try Arguments(Array(args.dropFirst()), command: "apple-books", flags: ["--json"], options: ["--library"])
        let store = parsed.value("--library").map { LibraryStore(root: URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true)) } ?? library
        let books = try await AppleBooksSource.books(catalogDirectory: catalogDirectory, folder: folder)
        let importer = AppleBooksImporter(library: store)

        if verb == "list" {
            try parsed.expectPositionals(0...0)
            let known = Dictionary(((try? store.allBooks()) ?? []).compactMap { entry in entry.book.sourceURL.map { ($0, entry.book.id) } },
                                   uniquingKeysWith: { first, _ in first })
            let listing = books.map { book in
                AppleBooksListing(id: book.id, title: book.title, author: book.authors.joined(separator: ", "), format: book.format.rawValue,
                                  size: book.size, imported: known[book.sourceURL] != nil, downloaded: book.downloaded, bookId: known[book.sourceURL])
            }
            out.stdout = parsed.has("--json") ? try json(listing) : listing.map {
                [$0.id, $0.format, $0.size.map(String.init) ?? "-", $0.imported ? "imported" : $0.downloaded ? "-" : "in-icloud", Self.cell($0.title), Self.cell($0.author)].joined(separator: "\t") + "\n"
            }.joined()
            return
        }

        try parsed.expectPositionals(1...Int.max, missing: "Which book? Give one or more ids from `coreader apple-books list`.")
        var records: [AppleBooksImportRecord] = []
        for id in parsed.positionals {
            guard let book = books.first(where: { $0.id == id }) else {
                records.append(.init(id: id, title: nil, status: "failed", bookId: nil, slug: nil, error: "No book with this id in Apple Books."))
                continue
            }
            do {
                let result = try await importer.importBook(book)
                records.append(.init(id: id, title: book.title, status: result.isDuplicate ? "exists" : "imported",
                                     bookId: result.entry.book.id, slug: result.entry.folder.lastPathComponent, error: nil))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                records.append(.init(id: id, title: book.title, status: "failed", bookId: nil, slug: nil, error: error.localizedDescription))
            }
        }
        // The result is on stdout even when some books failed; the exit code says so.
        out.stdout = parsed.has("--json") ? try json(records) : records.map {
            [$0.status, $0.slug ?? "-", Self.cell($0.title ?? $0.id), Self.cell($0.error ?? "")].joined(separator: "\t") + "\n"
        }.joined()
        if records.contains(where: { $0.status == "failed" }) { out.exitCode = 1 }
    }
}

#endif
