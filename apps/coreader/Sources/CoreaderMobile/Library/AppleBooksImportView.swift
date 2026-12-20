import CoreaderKit
import Observation
import SwiftUI

/// Pick books from Apple Books on the Mac that hosts Mastisk and copy them into the Coreader
/// library. An iPhone cannot read the Books app's library (its sandbox), so the Mac does the
/// reading; Apple Books itself is only read, and the copies reach the phone through the normal
/// library sync. The entry that opens this sheet shows only when the server offers it
/// (`AppModel.probeAppleBooks`). Uses system styles only, so it follows whatever theme the app has.
struct AppleBooksImportView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var model = AppleBooksImportModel()
    @State private var query = ""

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Apple Books")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(model.isFinished ? "Done" : "Cancel") { dismiss() }
                            .accessibilityIdentifier("apple-books-close")
                    }
                }
        }
        .task { await model.load(app.hub?.api, mac: app.appleBooksMac, preloaded: app.appleBookList) { app.updateAppleBookList($0) } }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView("Reading Apple Books on \(app.appleBooksMac)…").frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            ContentUnavailableView {
                Label("Can't read Apple Books on \(app.appleBooksMac)", systemImage: "books.vertical")
            } description: {
                Text(message)
            } actions: {
                Button("Try again") { Task { await model.load(app.hub?.api, mac: app.appleBooksMac) { app.updateAppleBookList($0) } } }
            }
        case .ready:
            list
        }
    }

    private var visible: [HubAppleBook] { model.books(matching: query) }

    private var list: some View {
        List {
            Section {
                ForEach(visible) { book in
                    AppleBookRow(book: book, state: model.state(of: book), isSelected: model.selection.contains(book.id)) {
                        model.toggle(book)
                    }
                }
            } header: {
                Text("These books are in Apple Books on \(app.appleBooksMac). Importing copies them into your library, and they sync to this iPhone. Apple Books is not changed.")
                    .textCase(nil).font(.footnote).padding(.bottom, 4)
            }
        }
        .listStyle(.plain)
        .accessibilityIdentifier("apple-books-list")
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Title or author")
        .overlay {
            if visible.isEmpty {
                ContentUnavailableView(query.isEmpty ? "No books in Apple Books on \(app.appleBooksMac)" : "No books match", systemImage: "magnifyingglass")
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !model.isFinished || model.isImporting {
                Button {
                    Task { await model.importSelected(app.hub?.api, app: app) }
                } label: {
                    Text(model.isImporting ? "Importing…" : model.selection.isEmpty ? "Select books to import" : "Import \(model.selection.count) \(model.selection.count == 1 ? "book" : "books")")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(model.selection.isEmpty || model.isImporting)
                .padding()
                .background(.bar)
                .accessibilityIdentifier("apple-books-import")
            }
        }
    }
}

private struct AppleBookRow: View {
    let book: HubAppleBook
    let state: AppleBookState
    let isSelected: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 12) {
                Image(systemName: book.format == "pdf" ? "doc.richtext" : "book.closed")
                    .font(.title3).foregroundStyle(.secondary).frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(book.title).font(.body).lineLimit(2)
                    Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                    if !book.downloaded, state == .available {
                        Text("In iCloud, not downloaded").font(.footnote).foregroundStyle(.orange)
                    }
                    if case .failed(let message) = state {
                        Text(message).font(.footnote).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                trailing
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!state.canSelect)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("apple-book-\(book.id)")
    }

    private var detail: String {
        var parts = [book.author, book.format.uppercased()]
        if let size = book.size { parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    @ViewBuilder
    private var trailing: some View {
        switch state {
        case .available:
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.title3).foregroundStyle(isSelected ? Color.accentColor : .secondary)
        case .waiting:
            Image(systemName: "clock").foregroundStyle(.secondary)
        case .importing:
            ProgressView()
        case .imported:
            Label("In library", systemImage: "checkmark").labelStyle(.titleAndIcon).font(.footnote).foregroundStyle(.green)
        case .failed:
            Image(systemName: isSelected ? "checkmark.circle.fill" : "exclamationmark.circle").font(.title3)
                .foregroundStyle(isSelected ? Color.accentColor : .red)
        }
    }
}

enum AppleBookState: Equatable {
    case available, waiting, importing, imported, failed(String)

    var canSelect: Bool {
        switch self {
        case .available, .failed: true
        case .waiting, .importing, .imported: false
        }
    }
}

@MainActor
@Observable
final class AppleBooksImportModel {
    enum Phase: Equatable { case loading, ready, failed(String) }

    private(set) var phase = Phase.loading
    private(set) var all: [HubAppleBook] = []
    private(set) var selection: Set<String> = []
    private(set) var isImporting = false
    /// Set once an import ran to the end; the button gives way to Done.
    private(set) var isFinished = false
    private var progress: [String: AppleBookState] = [:]

    func state(of book: HubAppleBook) -> AppleBookState {
        progress[book.id] ?? (book.imported ? .imported : .available)
    }

    func books(matching query: String) -> [HubAppleBook] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return all }
        return all.filter { book in
            let haystack = (book.title + " " + book.author).lowercased()
            return words.allSatisfy { haystack.contains($0) }
        }
    }

    func toggle(_ book: HubAppleBook) {
        guard !isImporting, state(of: book).canSelect else { return }
        if !selection.insert(book.id).inserted { selection.remove(book.id) }
    }

    /// Shows `preloaded` (what the probe found) at once, then asks again for the current list.
    func load(_ api: MastiskAPI?, mac: String, preloaded: [HubAppleBook] = [], remember: @escaping ([HubAppleBook]) -> Void) async {
        guard let api else { phase = .failed("Connect to Mastisk first: Settings, then Server."); return }
        if !preloaded.isEmpty, all.isEmpty { all = preloaded; phase = .ready } else if phase != .ready { phase = .loading }
        do {
            all = try await api.appleBooks().books
            remember(all)
            phase = .ready
        } catch {
            // A list already on screen stays; only an empty screen gets the explanation.
            if phase != .ready { phase = .failed(Self.message(error, mac: mac)) }
        }
    }

    /// One book per request, so each row shows its own progress and one failure (a
    /// copy-protected book, a timeout) leaves the rest alone. Then the library syncs so
    /// the copies come down to the phone.
    func importSelected(_ api: MastiskAPI?, app: AppModel) async {
        let mac = app.appleBooksMac
        guard let api, !selection.isEmpty, !isImporting else { return }
        isImporting = true
        let chosen = all.filter { selection.contains($0.id) }
        selection = []
        for book in chosen { progress[book.id] = .waiting }
        for book in chosen {
            progress[book.id] = .importing
            do {
                let result = try await api.importAppleBooks(ids: [book.id]).first
                progress[book.id] = result?.succeeded == true ? .imported : .failed(result?.error ?? "Mastisk did not report a result.")
            } catch {
                progress[book.id] = .failed(Self.message(error, mac: mac))
            }
        }
        isImporting = false
        // Failed rows stay selectable for another try; Done shows only when nothing is left to try.
        isFinished = !progress.values.contains { if case .failed = $0 { true } else { false } }
        await app.sync()
        await app.reloadBooks()
    }

    /// What went wrong and what to do about it. Apple Books is read on the Mac, so most fixes are there.
    private static func message(_ error: Error, mac: String) -> String {
        switch error as? HubError {
        case .http(404, _)?: "This Mastisk is too old to share Apple Books. Update Mastisk on \(mac), then try again."
        case .http(503, let message)?: "\(message) Apple Books is read on \(mac), not on this iPhone."
        case .http(_, let message)?: message
        case .unreachable?: "Could not reach Mastisk. Turn Tailscale on for this iPhone and check that \(mac) is awake."
        case .badResponse(let why)?: "Mastisk answered unexpectedly: \(why)"
        case nil: error.localizedDescription
        }
    }
}
