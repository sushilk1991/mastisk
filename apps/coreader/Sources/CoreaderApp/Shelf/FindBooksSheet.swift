import CoreaderKit
import CoreaderUI
import SwiftUI

/// Where the Find Books sheet looks.
enum BookSource: Hashable {
    case downloads, iCloudDrive, appleBooks
    case mac(OtherMac)

    var title: String {
        switch self {
        case .downloads: "Downloads"
        case .iCloudDrive: "iCloud Drive"
        case .appleBooks: "Apple Books"
        case .mac(let mac): mac.name
        }
    }

    var symbol: String {
        switch self {
        case .downloads: "arrow.down.circle"
        case .iCloudDrive: "icloud"
        case .appleBooks: "book"
        case .mac: "desktopcomputer"
        }
    }
}

/// What the sheet is showing: the places, what each holds, what is picked, and how each import went.
@MainActor @Observable
final class BookSearch {
    enum Phase: Equatable { case loading, failed(String), signIn, ready }
    enum Outcome: Equatable { case working, added, duplicate, failed(String) }
    enum Kind: String, CaseIterable { case all = "All", ebooks = "E-books", pdfs = "PDFs" }

    struct Item: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let detail: String
        let isPDF: Bool
        let inLibrary: Bool
        let bring: @MainActor (_ app: AppModel, _ designsCover: Bool) async throws -> LibraryStore.ImportResult
    }

    var source: BookSource
    var phase = Phase.loading
    var items: [Item] = []
    var query = ""
    var kind = Kind.all
    var selection: Set<String> = []
    var outcomes: [String: Outcome] = [:]
    var isImporting = false
    /// nil until the network has been asked.
    var macs: [OtherMac]?
    private var kept: [BookSource: [Item]] = [:]
    private var task: Task<Void, Never>?

    init(source: BookSource) { self.source = source }

    var visible: [Item] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        return items.filter { item in
            guard kind == .all || item.isPDF == (kind == .pdfs) else { return false }
            let text = (item.title + " " + item.subtitle).lowercased()
            return words.allSatisfy(text.contains)
        }
    }

    func canPick(_ item: Item) -> Bool { !item.inLibrary && outcomes[item.id] == nil }

    func findMacs() async { if macs == nil { macs = await Integrations.otherMacs() } }

    /// Looks in the chosen place, once: going back to a place shows what was found there.
    func look(_ app: AppModel, again: Bool = false) async {
        selection = []
        if !again, let items = kept[source] { self.items = items; phase = .ready; return }
        items = []
        phase = .loading
        let source = source
        do {
            let found = try await find(source, app)
            guard !Task.isCancelled, source == self.source else { return }
            kept[source] = found
            items = found
            phase = .ready
        } catch {
            guard !Task.isCancelled, source == self.source else { return }
            if case .mac = source, error as? BookFinderError == .signIn { phase = .signIn } else { phase = .failed(error.localizedDescription) }
        }
    }

    private func find(_ source: BookSource, _ app: AppModel) async throws -> [Item] {
        if source == .appleBooks {
            let known = Set(app.books.compactMap(\.book.sourceURL))
            return try await Task.detached { try await AppleBooksSource.books() }.value.map { book in
                var parts = [book.format.label]
                if let size = book.size { parts.append(size.fileSize) }
                if let progress = book.progress, progress > 0.005 { parts.append("\(Int((progress * 100).rounded()))% read") }
                if !book.downloaded { parts.append("in iCloud") }
                return Item(id: book.sourceURL, title: book.title, subtitle: book.authors.isEmpty ? "Unknown author" : book.authors.joined(separator: ", "),
                            detail: parts.joined(separator: " · "), isPDF: book.format == .pdf, inLibrary: known.contains(book.sourceURL)) {
                    try await $0.importer.importFromAppleBooks(book, designsCover: $1)
                }
            }
        }
        let finder: BookFinder
        if case .mac(let mac) = source {
            guard let remote = BookFinder(mac: mac, user: Self.user(for: mac)) else { throw BookFinderError.signIn }
            finder = remote
        } else {
            finder = Integrations.localBookFinder
        }
        let files = app.books.map(\.fileURL)
        // The same number of bytes is the same file, near enough to say so before copying it.
        let sizes = try await offMain { Set(files.compactMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? Int64 }) }
        return try await finder.find(in: source == .iCloudDrive ? .iCloudDrive : .downloads).map { book in
            var parts = [book.format.rawValue.uppercased(), book.size.fileSize]
            if !book.downloaded { parts.append("in iCloud") }
            let day = book.modified.formatted(date: .abbreviated, time: .omitted)
            return Item(id: "\(source.title)\u{0}\(book.path)", title: book.name, subtitle: book.folder.isEmpty ? day : "\(day) · \(book.folder)",
                        detail: parts.joined(separator: " · "), isPDF: book.format == .pdf, inLibrary: sizes.contains(book.size)) {
                try await $0.importer.importFound(book, with: finder, designsCover: $1)
            }
        }
    }

    // The user name on another Mac is often not the one here.
    static func user(for mac: OtherMac) -> String { AppPaths.defaults.string(forKey: "findBooks.user.\(mac.host)") ?? "" }
    static func setUser(_ user: String, for mac: OtherMac) { AppPaths.defaults.set(user, forKey: "findBooks.user.\(mac.host)") }

    /// One at a time: each book may wait on iCloud or the network, and a dozen at once would stall the Mac.
    func start(_ app: AppModel) {
        let queue = items.filter { selection.contains($0.id) }
        // Each designed cover is a run of the person's own agent. A big batch keeps the drawn
        // ones; a book's menu can still ask for a designed cover.
        let designsCovers = queue.count <= 10
        selection = []
        isImporting = true
        task = Task {
            for item in queue {
                outcomes[item.id] = .working
                do {
                    outcomes[item.id] = try await item.bring(app, designsCovers).isDuplicate ? .duplicate : .added
                } catch is CancellationError {
                    outcomes[item.id] = nil
                    break
                } catch {
                    outcomes[item.id] = .failed(error.localizedDescription)
                }
            }
            isImporting = false
        }
    }

    func stop() { task?.cancel() }
}

private extension Int64 {
    var fileSize: String { ByteCountFormatStyle(style: .file).format(self) }
}

/// Pick books from this Mac, iCloud, Apple Books or another Mac, and copy them in. Nothing
/// is moved or changed where it was found.
struct FindBooksSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var model: BookSearch
    @FocusState private var searching: Bool

    init(source: BookSource = .downloads) { _model = State(initialValue: BookSearch(source: source)) }

    var body: some View {
        HStack(spacing: 0) {
            places.frame(width: 250).frame(maxHeight: .infinity, alignment: .top).background(palette.surface)
            Hairline(vertical: true)
            VStack(alignment: .leading, spacing: 0) {
                results.frame(maxWidth: .infinity, maxHeight: .infinity)
                Hairline()
                footer.padding(.horizontal, 20).frame(height: 56)
            }
        }
        .frame(width: 880, height: 560)
        .background(palette.page)
        .task { await model.findMacs() }
        .task(id: model.source) { await model.look(app) }
        // Closing the sheet ends the batch; a book part-way is not left half in the library.
        .onDisappear { model.stop() }
    }

    // MARK: Places

    private var places: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("Find Books").font(Typo.display(18, weight: .semibold)).foregroundStyle(palette.ink)
                .accessibilityAddTraits(.isHeader)
                .padding(.leading, 10).padding(.bottom, 12)
            heading("This Mac")
            ForEach([BookSource.downloads, .iCloudDrive, .appleBooks], id: \.self) { row($0) }
            heading("Other Macs").padding(.top, 14)
            if let macs = model.macs {
                ForEach(macs) { row(.mac($0)) }
                Text(macs.isEmpty ? "None found. A Mac shows here when it is awake, on your Tailscale network, and has Remote Login on (System Settings > General > Sharing)."
                                  : "Looks in Downloads there.")
                    .font(Typo.ui(12)).foregroundStyle(palette.secondary).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10).padding(.top, 4)
            } else {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Looking…").font(Typo.ui(12)).foregroundStyle(palette.secondary) }
                    .padding(.horizontal, 10).padding(.top, 4)
            }
        }
        .padding(.horizontal, 10).padding(.top, 20)
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(Typo.ui(12, weight: .semibold)).foregroundStyle(palette.secondary)
            .accessibilityAddTraits(.isHeader).padding(.leading, 10).padding(.bottom, 3)
    }

    private func row(_ source: BookSource) -> some View {
        SidebarLabel(title: source.title, symbol: source.symbol, isOn: model.source == source) { model.source = source }
            .disabled(model.isImporting)
    }

    // MARK: Results

    @ViewBuilder private var results: some View {
        switch model.phase {
        case .loading:
            VStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(model.source == .iCloudDrive ? "Looking through iCloud Drive. The first time can take a minute or two." : "Looking in \(model.source.title)…")
                    .font(Typo.ui(13)).foregroundStyle(palette.secondary)
            }
        case .failed(let message):
            EmptyState(symbol: "exclamationmark.triangle", title: "Could not look there", message: message, actionTitle: "Try again") { Task { await model.look(app, again: true) } }
        case .signIn:
            if case .mac(let mac) = model.source { SignInHelp(mac: mac) { Task { await model.look(app, again: true) } }.id(mac) }
        case .ready where model.items.isEmpty:
            EmptyState(symbol: "books.vertical", title: "No books here", message: "There are no EPUB, PDF, MOBI or AZW3 files in \(model.source.title).",
                       actionTitle: "Look again") { Task { await model.look(app, again: true) } }
        case .ready:
            list
        }
    }

    private var list: some View {
        let visible = model.visible
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                SearchCapsule(prompt: "Search \(model.source.title)", text: $model.query, focus: $searching)
                Picker("Kind", selection: $model.kind) { ForEach(BookSearch.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            .padding(.horizontal, 20).frame(height: Shell.barHeight)
            Hairline()
            if visible.isEmpty {
                Text("Nothing here matches.").font(Typo.ui(13)).foregroundStyle(palette.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(visible) { item in
                            FoundRow(item: item, outcome: model.outcomes[item.id], selected: model.selection.contains(item.id),
                                     pickable: model.canPick(item) && !model.isImporting) {
                                if model.selection.contains(item.id) { model.selection.remove(item.id) } else { model.selection.insert(item.id) }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 12) {
            if model.phase == .ready, !model.items.isEmpty {
                let pickable = model.visible.filter(model.canPick)
                Button("Select All") { model.selection.formUnion(pickable.map(\.id)) }
                    .buttonStyle(.plain).font(Typo.ui(13, weight: .medium)).foregroundStyle(palette.accent)
                    .disabled(model.isImporting || pickable.isEmpty)
                if !model.selection.isEmpty, !model.isImporting {
                    Button("Clear") { model.selection = [] }.buttonStyle(.plain).font(Typo.ui(13, weight: .medium)).foregroundStyle(palette.accent)
                }
                Text(summary).font(Typo.ui(12.5).monospacedDigit()).foregroundStyle(palette.secondary)
            }
            Spacer()
            if model.isImporting {
                Button("Stop") { model.stop() }.keyboardShortcut(.cancelAction)
            } else {
                Button(model.outcomes.isEmpty ? "Cancel" : "Done") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(model.selection.isEmpty ? "Add" : "Add \(model.selection.count) Book\(model.selection.count == 1 ? "" : "s")") { model.start(app) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.selection.isEmpty)
            }
        }
    }

    private var summary: String {
        let added = model.outcomes.values.filter { $0 == .added }.count
        if model.isImporting { return "Adding… \(added) done" }
        // Picked rows can be hidden by a search; the count is of all of them.
        if !model.selection.isEmpty { return "\(model.selection.count) selected" }
        return added > 0 ? "\(added) added" : "\(model.visible.count) found"
    }
}

/// That Mac answered and turned the sign-in away: the user name is different there, or it does not know this Mac's key.
private struct SignInHelp: View {
    let mac: OtherMac
    let retry: () -> Void
    @Environment(\.palette) private var palette
    @State private var user: String

    init(mac: OtherMac, retry: @escaping () -> Void) {
        self.mac = mac
        self.retry = retry
        _user = State(initialValue: BookSearch.user(for: mac))
    }

    @State private var command = ""
    @FocusState private var naming: Bool
    private var name: String { user.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Sign in to \(mac.name)").font(Typo.display(20, weight: .semibold)).foregroundStyle(palette.ink).accessibilityAddTraits(.isHeader)
            Text("It answered, but did not accept this Mac. Your user name may be different there.")
                .font(Typo.ui(13.5)).foregroundStyle(palette.secondary)
            HStack(spacing: 8) {
                TextField("", text: $user, prompt: Text("User name on that Mac").foregroundStyle(palette.tertiary))
                    .textFieldStyle(.plain).font(Typo.ui(13)).foregroundStyle(palette.ink).accessibilityLabel("User name on that Mac")
                    .padding(.horizontal, 10).frame(width: 220, height: 28)
                    .background(palette.raised, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(palette.rule, lineWidth: 1))
                    .focused($naming)
                    .onSubmit(connect)
                Button("Connect", action: connect)
            }
            Text("If the name is right, that Mac does not have this one’s SSH key yet. Run this once in Terminal; it asks for your password on that Mac:")
                .font(Typo.ui(13.5)).foregroundStyle(palette.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Text(command).font(Typo.mono(12.5)).foregroundStyle(palette.ink).textSelection(.enabled)
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(command, forType: .string)
                }
                .accessibilityLabel("Copy command")
            }
        }
        .frame(width: 500, alignment: .leading)
        .onAppear { DispatchQueue.main.async { naming = true } }
        .task(id: name) { command = await Integrations.signInCommand(host: mac.host, user: name) }
    }

    private func connect() {
        BookSearch.setUser(name, for: mac)
        retry()
    }
}

private struct FoundRow: View {
    @Environment(\.palette) private var palette
    let item: BookSearch.Item
    let outcome: BookSearch.Outcome?
    let selected: Bool
    let pickable: Bool
    let toggle: () -> Void

    var body: some View {
        Button { if pickable || selected { toggle() } } label: {
            HStack(spacing: 12) {
                checkbox
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title).font(Typo.ui(13.5)).foregroundStyle(palette.ink).lineLimit(2).multilineTextAlignment(.leading)
                    Text(item.subtitle).font(Typo.ui(12)).foregroundStyle(palette.secondary).lineLimit(1).truncationMode(.middle)
                }
                .help("\(item.title)\n\(item.subtitle)")
                Spacer(minLength: 12)
                status
            }
            .padding(.horizontal, 20).padding(.vertical, 9)
            .contentShape(Rectangle())
            .background(selected ? palette.selection.opacity(0.35) : .clear)
            .overlay(alignment: .bottom) { Hairline().padding(.leading, 49) }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(item.title), \(item.subtitle), \(item.detail)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var checkbox: some View {
        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
            .fill(selected ? palette.accentFill : .clear)
            .overlay(RoundedRectangle(cornerRadius: 4.5, style: .continuous).strokeBorder(selected ? palette.accentFill : palette.secondary, lineWidth: 1.2))
            .overlay { if selected { Image(systemName: "checkmark").font(.system(size: 9.5, weight: .heavy)).foregroundStyle(.white) } }
            .frame(width: 17, height: 17)
            .opacity(item.inLibrary || outcome != nil ? 0.35 : 1)
            .accessibilityHidden(true)
    }

    @ViewBuilder private var status: some View {
        switch outcome {
        case .working:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small).scaleEffect(0.7)
                Text("Adding…").font(Typo.ui(12)).foregroundStyle(palette.secondary)
            }
        case .added:
            Label("Added", systemImage: "checkmark").font(Typo.ui(12, weight: .medium)).foregroundStyle(palette.accent)
        case .duplicate:
            Text("Already in your library").font(Typo.ui(12)).foregroundStyle(palette.secondary)
        case .failed(let message):
            Text(message).font(Typo.ui(12)).foregroundStyle(palette.danger).lineLimit(2).multilineTextAlignment(.trailing)
                .frame(maxWidth: 280, alignment: .trailing).help(message)
        case nil:
            Text(item.inLibrary ? "In your library" : item.detail).font(Typo.ui(12).monospacedDigit()).foregroundStyle(palette.secondary)
        }
    }
}
