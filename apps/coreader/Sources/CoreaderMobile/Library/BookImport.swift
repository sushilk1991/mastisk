import CoreaderKit
import CoreaderUI
import Observation
import PDFKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// What Coreader takes from Files, Mail or Safari. EPUB and PDF are system types; Kindle files
/// are matched by extension (the app also declares them in Info.plist for "Open in").
enum BookFileTypes {
    static let extensions = ["epub", "pdf", "mobi", "azw3", "azw", "prc"]
    static let picker: [UTType] = [.epub, .pdf] + ["mobi", "azw3", "azw", "prc"].compactMap { UTType(filenameExtension: $0) }

    static func accepts(_ url: URL) -> Bool { extensions.contains(url.pathExtension.lowercased()) }
}

/// One batch of books being added: copied into the library, read for title, author and cover,
/// then sent to Mastisk by the library sync. Its steps are what the progress sheet shows.
@MainActor
@Observable
final class BookImportSession: Identifiable {
    enum Step: Equatable {
        case waiting, reading
        case added(String)
        case duplicate(String)
        case failed(String)

        var isDone: Bool {
            switch self {
            case .added, .duplicate, .failed: true
            case .waiting, .reading: false
            }
        }
    }

    /// Where the books are on their way to the server.
    enum Delivery: Equatable {
        case notYet, sending, sent
        /// On this phone but not on Mastisk yet, and why.
        case waiting(String)
    }

    struct Item: Identifiable {
        let id = UUID()
        let url: URL
        var name: String
        var size: Int64?
        var step = Step.waiting
        var entryID: String?
    }

    let id = UUID()
    private(set) var items: [Item]
    private(set) var delivery = Delivery.notYet
    private(set) var isFinished = false

    init(urls: [URL]) {
        items = urls.map { Item(url: $0, name: $0.deletingPathExtension().lastPathComponent) }
    }

    /// The one new book, when a single one was added: the sheet offers to read it.
    var newBookID: String? {
        let added = items.filter { if case .added = $0.step { true } else { false } }
        return added.count == 1 ? added[0].entryID : nil
    }

    var addedCount: Int { items.count { if case .added = $0.step { true } else { false } } }

    func run(app: AppModel) async {
        for index in items.indices {
            items[index].step = .reading
            let url = items[index].url
            guard BookFileTypes.accepts(url) else {
                items[index].step = .failed("Coreader opens EPUB, PDF, MOBI and AZW3 files.")
                continue
            }
            guard let writer = app.writer else { items[index].step = .failed("The library is not open."); continue }
            do {
                let result = try await Self.bring(url, into: writer)
                items[index].size = result.size
                items[index].entryID = result.entry.id
                items[index].step = result.isDuplicate ? .duplicate(result.entry.book.title) : .added(result.entry.book.title)
            } catch {
                items[index].step = .failed(error.localizedDescription)
            }
        }
        await app.reloadBooks()
        if addedCount > 0 { await deliver(app) }
        isFinished = true
    }

    /// The sync that uploads the new books. A sync already running may have missed the files, so
    /// wait for it, run another, and read the outcome from what is still pending.
    private func deliver(_ app: AppModel) async {
        guard !app.needsConnection else {
            delivery = .waiting("Connect to Mastisk in Settings and they will be sent.")
            return
        }
        delivery = .sending
        while app.isSyncing { try? await Task.sleep(for: .milliseconds(250)) }
        await app.sync()
        if app.libraryOffline {
            delivery = .waiting("Mastisk is not reachable. Saved on this phone; it uploads when Mastisk is.")
        } else if let problem = app.libraryProblem {
            delivery = .waiting(problem)
        } else if app.pendingChanges > 0 {
            delivery = .waiting("Still sending. Sync again from Settings if this stays.")
        } else {
            delivery = .sent
        }
    }

    // MARK: Copying in

    private struct Brought: Sendable {
        var entry: BookEntry
        var isDuplicate: Bool
        var size: Int64?
    }

    /// Copies the file out of Files (or the app's Inbox), reads what the book says about itself,
    /// and adds it in the writer's turn so it never meets a sync halfway.
    private nonisolated static func bring(_ source: URL, into writer: LibraryWriter) async throws -> Brought {
        let staged = try await Task.detached(priority: .userInitiated) { try stage(source) }.value
        defer { try? FileManager.default.removeItem(at: staged.deletingLastPathComponent()) }
        let size = (try? staged.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
        let facts = await Task.detached(priority: .userInitiated) { inspect(staged) }.value
        let result = try await writer.perform { try $0.importFileReportingDuplicate(at: staged, metadata: facts.metadata) }
        if !result.isDuplicate, let cover = facts.cover {
            _ = try? await writer.perform { try $0.setCover(cover.data, fileExtension: cover.ext, generated: false, forBookID: result.entry.id) }
        }
        // A file handed over by another app lands in this app's Inbox; it is ours to clear.
        if source.path.contains("/Inbox/") { try? FileManager.default.removeItem(at: source) }
        return Brought(entry: result.entry, isDuplicate: result.isDuplicate, size: size)
    }

    /// A private copy, read through file coordination so a book that is only in iCloud Drive is
    /// downloaded first.
    private nonisolated static func stage(_ source: URL) throws -> URL {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("import-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appendingPathComponent(source.lastPathComponent)
        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordinationError) { readable in
            do { try FileManager.default.copyItem(at: readable, to: copy) } catch { copyError = error }
        }
        if let error = coordinationError ?? copyError {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return copy
    }

    private struct Facts: Sendable {
        var metadata = ImportMetadata()
        var cover: (data: Data, ext: String)?
    }

    private nonisolated static func inspect(_ file: URL) -> Facts {
        var facts = Facts()
        switch file.pathExtension.lowercased() {
        case "epub":
            guard let info = EPUBInfo.read(from: file) else { break }
            facts.metadata = ImportMetadata(title: info.title, authors: info.authors.isEmpty ? nil : info.authors, summary: info.summary.map(PlainText.from),
                                            publisher: info.publisher, year: info.year, language: info.language)
            facts.cover = info.cover.map { ($0, info.coverExtension) }
        case "pdf":
            guard let document = PDFDocument(url: file) else { break }
            let attributes = document.documentAttributes ?? [:]
            let title = (attributes[PDFDocumentAttribute.titleAttribute] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let author = (attributes[PDFDocumentAttribute.authorAttribute] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            // Word and friends leave their own file name in the title field.
            let usable = title.flatMap { $0.isEmpty || $0.hasPrefix("Microsoft Word") || $0.hasSuffix(".docx") || $0.hasSuffix(".indd") ? nil : $0 }
            facts.metadata = ImportMetadata(title: usable, authors: author.flatMap { $0.isEmpty ? nil : [$0] }, pageCount: document.pageCount)
            if let page = document.page(at: 0) {
                let size = CGSize(width: 600, height: 900)
                facts.cover = page.thumbnail(of: size, for: .cropBox).jpegData(compressionQuality: 0.85).map { ($0, "jpg") }
            }
        default:
            break
        }
        return facts
    }
}

/// The progress sheet: each file with its step, then the trip to Mastisk.
struct BookImportSheet: View {
    let session: BookImportSession
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(session.items) { ImportRow(item: $0) }
                }
                if session.addedCount > 0 {
                    Section {
                        deliveryRow
                    } footer: {
                        Text("Books you add here are kept on your Mastisk, so they appear on your Mac and your other devices too.")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .pageBackground(palette)
            .navigationTitle(session.isFinished ? "Added" : "Adding books")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("import-done")
                }
            }
            .safeAreaInset(edge: .bottom) {
                if session.isFinished, let id = session.newBookID, let entry = app.entry(id: id) {
                    Button {
                        dismiss()
                        app.open(entry)
                    } label: {
                        Label("Read now", systemImage: "book").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.accentFill)
                    .controlSize(.large)
                    .padding()
                    .background(.bar)
                    .accessibilityIdentifier("import-read")
                }
            }
        }
        .interactiveDismissDisabled(!session.isFinished)
        .accessibilityIdentifier("import-sheet")
    }

    private var deliveryRow: some View {
        HStack(spacing: 12) {
            switch session.delivery {
            case .notYet, .sending:
                ProgressView()
                Text("Sending to Mastisk…")
            case .sent:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(palette.positive)
                Text("On Mastisk")
            case .waiting(let why):
                Image(systemName: "clock").foregroundStyle(palette.secondary)
                Text(why).font(.footnote).foregroundStyle(palette.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("import-delivery")
    }
}

private struct ImportRow: View {
    let item: BookImportSession.Item
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: item.url.pathExtension.lowercased() == "pdf" ? "doc.richtext" : "book.closed")
                .font(.title3).foregroundStyle(palette.secondary).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Typo.ui(16)).foregroundStyle(palette.ink).lines(2)
                Text(detail).font(.footnote).foregroundStyle(failed ? palette.danger : palette.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            trailing
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("import-row")
    }

    private var failed: Bool { if case .failed = item.step { true } else { false } }

    private var title: String {
        switch item.step {
        case .added(let title), .duplicate(let title): title
        default: item.name
        }
    }

    private var detail: String {
        let size = item.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        switch item.step {
        case .waiting: return "Waiting"
        case .reading: return "Adding to your library…"
        case .added: return ["Added", size].compactMap { $0 }.joined(separator: " · ")
        case .duplicate: return "Already in your library"
        case .failed(let why): return why
        }
    }

    @ViewBuilder
    private var trailing: some View {
        switch item.step {
        case .waiting: Image(systemName: "clock").foregroundStyle(palette.tertiary)
        case .reading: ProgressView()
        case .added: Image(systemName: "checkmark.circle.fill").foregroundStyle(palette.positive)
        case .duplicate: Image(systemName: "checkmark.circle").foregroundStyle(palette.secondary)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(palette.danger)
        }
    }
}
