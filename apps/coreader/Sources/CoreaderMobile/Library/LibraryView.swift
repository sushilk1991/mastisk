import CoreaderKit
import SwiftUI

struct LibraryView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var filter = ShelfFilter()
    /// The card width grows with the text size, so large text gets wider cards, not squeezed ones.
    @ScaledMetric(relativeTo: .body) private var cardWidth: CGFloat = 104

    var body: some View {
        @Bindable var app = app
        NavigationStack(path: $app.libraryPath) {
            Group {
                if app.needsConnection {
                    ConnectPrompt()
                } else {
                    shelf
                }
            }
            .navigationTitle("Library")
            .navigationBarTitleDisplayMode(.large)
            .navigationDestination(for: String.self) { BookDetailView(bookID: $0) }
        }
    }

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
                LazyVGrid(columns: [GridItem(.adaptive(minimum: cardWidth), spacing: 16, alignment: .top)], spacing: 20) {
                    ForEach(books) { entry in
                        NavigationLink(value: entry.id) { BookCard(entry: entry, width: cardWidth) }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("book-\(entry.id)")
                    }
                }
                .padding(16)
            }
        }
        .background(palette.page)
        .searchable(text: $filter.query, prompt: "Title, author or tag")
        .refreshable { await app.sync(); await app.reloadBooks() }
        .toolbar {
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
                Text("Add books on your Mac. They appear here after the next sync.")
                    .font(Typo.ui(15)).foregroundStyle(palette.secondary).multilineTextAlignment(.center)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity)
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
            Text(ProgressText.line(for: entry.book))
                .font(Typo.ui(12))
                .foregroundStyle(palette.secondary)
                .lines(1)
        }
        .frame(width: width, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityValue(app.notDownloaded.contains(entry.id) ? "Not downloaded" : "")
    }
}
