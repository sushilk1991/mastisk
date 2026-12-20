import CoreaderKit
import CoreaderUI
import SwiftUI

/// What the Apple Books sheet is showing: the catalog, what is picked, and how each import went.
@MainActor @Observable
final class AppleBooksImport {
    enum Phase: Equatable { case loading, failed(String), ready }
    enum Item: Equatable { case working, added, duplicate, failed(String) }

    var phase = Phase.loading
    var books: [AppleBooksEntry] = []
    var selection: Set<String> = []
    var results: [String: Item] = [:]
    var isImporting = false
    private var task: Task<Void, Never>?

    func load() async {
        do {
            books = try await offMain { try AppleBooksCatalog.books(inDatabaseAt: AppleBooksCatalog.locateDatabase()) }
            phase = .ready
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    /// One at a time: each book may wait on iCloud and a zip, and a dozen at once would stall the Mac.
    func start(_ app: AppModel) {
        let queue = books.filter { selection.contains($0.id) }
        selection = []
        isImporting = true
        task = Task {
            for book in queue {
                results[book.id] = .working
                do {
                    let result = try await app.importer.importFromAppleBooks(book)
                    results[book.id] = result.isDuplicate ? .duplicate : .added
                } catch is CancellationError {
                    results[book.id] = nil
                    break
                } catch {
                    results[book.id] = .failed(error.localizedDescription)
                }
            }
            isImporting = false
        }
    }

    func stop() { task?.cancel() }
}

/// Pick books from the Apple Books library and copy them in. Books keeps its own files as they are.
struct AppleBooksSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var model = AppleBooksImport()
    @State private var query = ""

    private var inLibrary: Set<String> { Set(app.books.compactMap(\.book.sourceURL)) }

    private var visible: [AppleBooksEntry] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return model.books }
        return model.books.filter { book in
            let text = (book.title + " " + book.authors.joined(separator: " ")).lowercased()
            return words.allSatisfy(text.contains)
        }
    }

    /// Rows that can still be picked: not in the library, not already done or running.
    private func pickable(_ book: AppleBooksEntry) -> Bool {
        !inLibrary.contains(book.sourceURL) && model.results[book.id] == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Import from Apple Books").font(Typo.display(20)).foregroundStyle(palette.ink)
            Text("Pick books to copy into your library. Apple Books keeps its own copies untouched.")
                .font(Typo.ui(12.5)).foregroundStyle(palette.secondary).padding(.top, 4)

            if model.phase == .ready {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(palette.tertiary)
                    TextField("Search title or author", text: $query).textFieldStyle(.plain).font(Typo.ui(14))
                }
                .padding(.horizontal, 12).frame(height: 38)
                .background(palette.raised, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(palette.rule, lineWidth: 1))
                .padding(.top, 16)
            }

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.surface.opacity(0.5), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(palette.rule, lineWidth: 0.5))
                .padding(.top, 12)

            HStack(spacing: 12) {
                if model.phase == .ready {
                    Button("Select All") { model.selection.formUnion(visible.filter(pickable).map(\.id)) }
                        .buttonStyle(.plain).font(Typo.ui(12.5, weight: .medium)).foregroundStyle(palette.accent)
                        .disabled(model.isImporting || !visible.contains(where: pickable))
                    Text(summary).font(Typo.ui(12).monospacedDigit()).foregroundStyle(palette.tertiary)
                }
                Spacer()
                if model.isImporting {
                    Button("Stop") { model.stop() }.keyboardShortcut(.cancelAction)
                } else {
                    Button(model.results.isEmpty ? "Cancel" : "Done") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button(model.selection.count > 1 ? "Import \(model.selection.count) Books" : "Import") { model.start(app) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.selection.isEmpty)
                }
            }
            .padding(.top, 16)
        }
        .padding(26)
        .frame(width: 640, height: 600)
        .background(palette.page)
        .task { await model.load() }
        // Closing the sheet ends the batch; a book part-way is not left half in the library.
        .onDisappear { model.stop() }
    }

    private var summary: String {
        if model.isImporting { return "Importing…" }
        if !model.selection.isEmpty { return "\(model.selection.count) selected" }
        let added = model.results.values.filter { $0 == .added }.count
        return added > 0 ? "\(added) added" : "\(model.books.count) books"
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView().controlSize(.small)
        case .failed(let message):
            notice("Apple Books can't be read", message)
        case .ready where model.books.isEmpty:
            notice("Nothing to import", "Apple Books has no EPUBs or PDFs on this Mac.")
        case .ready where visible.isEmpty:
            notice("No matches", "No book matches “\(query)”.")
        case .ready:
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(visible) { book in
                        AppleBooksRow(book: book, inLibrary: inLibrary.contains(book.sourceURL), result: model.results[book.id],
                                      selected: model.selection.contains(book.id), locked: model.isImporting) {
                            if model.selection.contains(book.id) { model.selection.remove(book.id) } else { model.selection.insert(book.id) }
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func notice(_ title: String, _ detail: String) -> some View {
        VStack(spacing: 6) {
            Text(title).font(Typo.display(16)).foregroundStyle(palette.ink)
            Text(detail).font(Typo.ui(12.5)).foregroundStyle(palette.secondary).multilineTextAlignment(.center).lineSpacing(2)
        }
        .padding(30)
    }
}

private struct AppleBooksRow: View {
    @Environment(\.palette) private var palette
    let book: AppleBooksEntry
    let inLibrary: Bool
    let result: AppleBooksImport.Item?
    let selected: Bool
    let locked: Bool
    let toggle: () -> Void

    private var pickable: Bool { !inLibrary && result == nil && !locked }

    var body: some View {
        Button { if pickable || selected { toggle() } } label: {
            HStack(spacing: 12) {
                checkbox
                VStack(alignment: .leading, spacing: 3) {
                    Text(book.title).font(Typo.ui(13.5)).foregroundStyle(palette.ink)
                        .lineLimit(2).multilineTextAlignment(.leading)
                    // Always a second line, so rows keep one rhythm; some books carry no author.
                    Text(book.authors.isEmpty ? "Unknown author" : book.authors.joined(separator: ", "))
                        .font(Typo.ui(12)).foregroundStyle(book.authors.isEmpty ? palette.tertiary : palette.secondary).lineLimit(1)
                }
                .help(([book.title] + book.authors).joined(separator: "\n"))
                Spacer(minLength: 12)
                status
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            .contentShape(Rectangle())
            .background(selected ? palette.selection.opacity(0.35) : .clear)
            .overlay(alignment: .bottom) { Rectangle().fill(palette.rule.opacity(0.5)).frame(height: 0.5).padding(.leading, 43) }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(([book.title] + book.authors).joined(separator: ", "))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// A square checkbox with a visible outline on the row background, filled when picked.
    private var checkbox: some View {
        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
            .fill(selected ? palette.accent : .clear)
            .overlay(RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                .strokeBorder(selected ? palette.accent : palette.secondary, lineWidth: 1.2))
            .overlay {
                if selected { Image(systemName: "checkmark").font(.system(size: 9.5, weight: .heavy)).foregroundStyle(.white) }
            }
            .frame(width: 17, height: 17)
            .opacity(inLibrary || result != nil ? 0.35 : 1)
            .accessibilityHidden(true)
    }

    @ViewBuilder private var status: some View {
        switch result {
        case .working:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small).scaleEffect(0.7)
                Text("Importing…").font(Typo.ui(11.5)).foregroundStyle(palette.secondary)
            }
        case .added:
            Label("Added", systemImage: "checkmark").font(Typo.ui(11.5, weight: .medium)).foregroundStyle(palette.accent)
        case .duplicate:
            Text("Already in your library").font(Typo.ui(11.5)).foregroundStyle(palette.secondary)
        case .failed(let message):
            Text(message).font(Typo.ui(11.5)).foregroundStyle(palette.danger).lineLimit(2).multilineTextAlignment(.trailing)
                .frame(maxWidth: 280, alignment: .trailing).help(message)
        case nil:
            if inLibrary {
                Text("In your library").font(Typo.ui(11.5)).foregroundStyle(palette.tertiary)
            } else {
                Text(detail).font(Typo.ui(11.5).monospacedDigit()).foregroundStyle(palette.tertiary)
            }
        }
    }

    private var detail: String {
        var parts = [book.format.label]
        if let size = book.size { parts.append(ByteCountFormatStyle(style: .file).format(size)) }
        if let progress = book.progress, progress > 0.005 { parts.append("\(Int((progress * 100).rounded()))% read") }
        return parts.joined(separator: " · ")
    }
}
