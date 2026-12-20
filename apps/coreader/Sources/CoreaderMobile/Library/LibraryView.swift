import CoreaderKit
import CoreaderUI
import SwiftUI

struct LibraryView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var filter = ShelfFilter()
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var shelfWidth: CGFloat = 0
    @State private var showAppleBooks = false
    @State private var picking = false
    @State private var sharePayload: BookSharing.Payload?
    @State private var shareProblem: String?

    var body: some View {
        Group {
            if app.needsConnection {
                ConnectPrompt()
            } else {
                shelf
            }
        }
        .navigationTitle("Library")
        .navigationBarTitleDisplayMode(.large)
    }

    @Environment(\.dynamicTypeSize) private var typeSize
    private var grid: ShelfGrid { ShelfGrid(width: shelfWidth, isPhone: sizeClass == .compact, largeText: typeSize.isAccessibilitySize) }

    private var books: [BookEntry] { filter.apply(to: app.books) }

    private var shelf: some View {
        ScrollView {
            // In the scrolling content, under the large title: as a safe-area inset it sat
            // on top of the title and left a gap above the shelf.
            Picker("Show", selection: $filter.tab) {
                ForEach(ShelfFilter.Tab.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("shelf-filter")
            .padding(.horizontal, 16)
            .padding(.top, 4)
            if books.isEmpty {
                emptyState
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(grid.cardWidth), spacing: grid.spacing, alignment: .top), count: grid.columns),
                          spacing: 20) {
                    ForEach(books) { entry in
                        NavigationLink(value: AppRoute.book(entry.id)) { BookCard(entry: entry, width: grid.cardWidth) }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("book-\(entry.id)")
                            .contextMenu { BookShareButtons(entry: entry) { share($0, entry) } }
                    }
                }
                .padding(ShelfGrid.margin)
            }
        }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { shelfWidth = $0 }
        .background(palette.page)
        .searchable(text: $filter.query, prompt: "Title, author or tag")
        .refreshable { await app.sync(); await app.reloadBooks() }
        .sheet(isPresented: $showAppleBooks) { AppleBooksImportView() }
        .sheet(item: $sharePayload) { ShareSheet(items: $0.items).presentationDetents([.medium, .large]) }
        .fileImporter(isPresented: $picking, allowedContentTypes: BookFileTypes.picker, allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { app.importBooks(from: urls) }
        }
        .alert("Could not share", isPresented: Binding(get: { shareProblem != nil }, set: { if !$0 { shareProblem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(shareProblem ?? "")
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { addMenu }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Sort by", selection: $filter.sort) {
                        ForEach(ShelfFilter.Sort.allCases) { Text($0.title).tag($0) }
                    }
                } label: {
                    Label("Sort", systemImage: "arrow.up.arrow.down")
                }
                .accessibilityIdentifier("sort-menu")
            }
        }
    }

    /// Every way a book gets here, in one place.
    private var addMenu: some View {
        Menu {
            Button { picking = true } label: { Label("Import from Files…", systemImage: "folder") }
                .accessibilityIdentifier("import-files")
            if case .available(let mac) = app.appleBooks {
                Button { showAppleBooks = true } label: { Label("From Apple Books on \(mac)", systemImage: "books.vertical") }
                    .accessibilityIdentifier("apple-books-button")
            }
            Divider()
            Button { Task { await app.sync(); await app.reloadBooks() } } label: {
                Label(app.isSyncing ? "Syncing…" : "Sync Now", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(app.isSyncing)
            .accessibilityIdentifier("library-sync")
        } label: {
            Label("Add books", systemImage: "plus")
        }
        .accessibilityIdentifier("library-add")
    }

    private func share(_ kind: BookSharing.Kind, _ entry: BookEntry) {
        Task {
            let prepared = await BookSharing.prepare(kind, entry: entry, app: app)
            sharePayload = prepared.payload
            shareProblem = prepared.problem
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        VStack(spacing: 8) {
            if !app.booksLoaded {
                ProgressView()
            } else if filter.isFiltering {
                Text("No books match.").font(Typo.display(20)).foregroundStyle(palette.ink)
                Button("Clear filters") { filter = ShelfFilter(sort: filter.sort) }
            } else {
                Text("No books yet").font(Typo.display(20)).foregroundStyle(palette.ink)
                Text("Tap + to import EPUB, PDF, MOBI or AZW3 files from Files. Books added on your Mac appear here after the next sync.")
                    .font(Typo.ui(15)).foregroundStyle(palette.secondary).multilineTextAlignment(.center)
                Button { picking = true } label: { Label("Import from Files", systemImage: "folder") }
                    .buttonStyle(.borderedProminent).tint(palette.accentFill).controlSize(.large).padding(.top, 8)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity)
    }
}

/// Three covers across a phone (two on the smallest), about 110 to 130 pt wide, so a title
/// gets two readable lines and the progress line fits. An iPad gets as many as fit at the
/// same size (four beside the sidebar in portrait). At the accessibility text sizes a cover
/// needs about 300 pt before its title stops breaking inside words: one per row on a phone.
struct ShelfGrid {
    static let margin: CGFloat = 16
    let spacing: CGFloat = 14
    let columns: Int
    let cardWidth: CGFloat

    init(width: CGFloat, isPhone: Bool, largeText: Bool = false) {
        let usable = max(width - 2 * Self.margin, 0)
        let fit = Int((usable + spacing) / ((largeText ? 300 : 110) + spacing))
        columns = largeText ? max(fit, 1) : isPhone ? min(max(fit, 2), 3) : max(fit, 3)
        cardWidth = max(((usable - CGFloat(columns - 1) * spacing) / CGFloat(columns)).rounded(.down), 60)
    }
}

private struct BookCard: View {
    let entry: BookEntry
    let width: CGFloat
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CoverView(entry: entry, width: width)
                .overlay(alignment: .bottomTrailing) {
                    // Not on this phone yet: it downloads when opened.
                    if app.notDownloaded.contains(entry.id) {
                        Image(systemName: "icloud.and.arrow.down")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(5)
                            .background(.black.opacity(0.55), in: Circle())
                            .padding(5)
                            .accessibilityIdentifier("cloud-\(entry.id)")
                    }
                }
            Text(entry.book.title)
                .font(Typo.display(13, weight: .semibold))
                .foregroundStyle(palette.ink)
                .lines(2)
            // Never cut: the line is short, and wraps rather than truncates at large text sizes.
            Text(ProgressText.line(for: entry.book))
                .font(Typo.ui(12))
                .foregroundStyle(palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: width, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityValue(app.notDownloaded.contains(entry.id) ? "Not downloaded" : "")
    }
}
