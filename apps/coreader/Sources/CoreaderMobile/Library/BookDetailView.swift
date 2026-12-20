import CoreaderKit
import CoreaderUI
import SwiftUI

struct BookDetailView: View {
    let bookID: String
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.palette) private var palette
    @State private var errorText: String?
    @State private var sharePayload: BookSharing.Payload?
    @State private var isPreparingShare = false

    var body: some View {
        if let entry = app.entry(id: bookID) {
            content(entry)
        } else {
            Text("This book is no longer in the library.")
                .foregroundStyle(palette.secondary)
        }
    }

    private func content(_ entry: BookEntry) -> some View {
        let book = entry.book
        let titleParts = BookTitle(book.title)
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Beside the cover the title has about 200 pt; at the accessibility sizes that
                // breaks words, so the title goes under the cover.
                let header = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
                    : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
                header {
                    CoverView(entry: entry, width: 120)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(titleParts.title).font(Typo.display(24, weight: .semibold)).foregroundStyle(palette.ink)
                        if let subtitle = titleParts.subtitle {
                            Text(subtitle).font(Typo.display(16)).foregroundStyle(palette.secondary)
                        }
                        if !book.authorLine.isEmpty {
                            Text(book.authorLine).font(Typo.ui(15)).foregroundStyle(palette.secondary)
                        }
                        Text(([ProgressText.line(for: book)] + (book.year.map { [String($0)] } ?? [])).joined(separator: " · "))
                            .font(Typo.ui(13)).foregroundStyle(palette.tertiary)
                            .accessibilityIdentifier("detail-progress")
                    }
                }

                Button {
                    // A finished book is read again from the first page.
                    app.open(entry, link: ReadAction.startsFromTheTop(book) ? .location(bookID: entry.id, locator: Locator(fraction: 0)) : nil)
                } label: {
                    Label(ReadAction.title(for: book), systemImage: "book")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.accentFill)
                .controlSize(.large)
                .accessibilityIdentifier("read-button")

                Button { app.ask(scope: .book(entry)) } label: {
                    Label("Ask about this book", systemImage: "sparkles").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityIdentifier("ask-about-book")

                fileRow(entry)

                VStack(alignment: .leading, spacing: 8) {
                    Text("Status").sectionLabel(palette)
                    Picker("Status", selection: statusBinding(entry)) {
                        ForEach(ReadingStatus.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("status-picker")
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Rating").sectionLabel(palette)
                    RatingStars(rating: book.rating) { stars in
                        Task { errorText = await app.updateBook(entry) { $0.settingRating(stars) } }
                    }
                }

                // Books imported before descriptions were cleaned at import still hold entities.
                if let summary = book.summary.map(PlainText.from).map(titleParts.droppingSubtitle), !summary.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("About").sectionLabel(palette)
                        Text(summary).font(Typo.serif(16)).foregroundStyle(palette.ink)
                    }
                }

                related(entry)

                if let errorText {
                    Text(errorText).font(Typo.ui(13)).foregroundStyle(palette.danger)
                }
            }
            .padding(20)
        }
        .background(palette.page)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if isPreparingShare {
                    ProgressView()
                } else {
                    Menu {
                        BookShareButtons(entry: entry) { kind in share(kind, entry) }
                    } label: {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                    .accessibilityIdentifier("book-share")
                }
            }
        }
        .sheet(item: $sharePayload) { ShareSheet(items: $0.items).presentationDetents([.medium, .large]) }
        // The notes graph is built once and shared with the Graph screen; this only asks for
        // it when nothing has built it yet.
        .task { if let writer = app.writer { await app.graphStore.loadBooks(writer, tick: app.libraryTick, refresh: false) } }
    }

    /// Books that share ideas with this one: a tag or phrase both touch, or highlights that
    /// echo each other (`GraphData.relatedBooks`).
    @ViewBuilder
    private func related(_ entry: BookEntry) -> some View {
        if let graph = app.graphStore.books.data {
            let books = graph.relatedBooks(to: entry.id).filter { app.entry(id: graph.nodes[$0.book].id) != nil }
            if !books.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Related").sectionLabel(palette)
                    ForEach(books, id: \.book) { match in
                        let id = graph.nodes[match.book].id
                        NavigationLink(value: AppRoute.book(id)) {
                            HStack {
                                Text(graph.nodes[match.book].title).font(Typo.ui(15)).foregroundStyle(palette.ink).lineLimit(2).multilineTextAlignment(.leading)
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(palette.tertiary).accessibilityHidden(true)
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Divider()
                    }
                }
                .accessibilityIdentifier("related-books")
            }
        }
    }

    private func share(_ kind: BookSharing.Kind, _ entry: BookEntry) {
        isPreparingShare = true
        errorText = nil
        Task {
            let prepared = await BookSharing.prepare(kind, entry: entry, app: app)
            isPreparingShare = false
            sharePayload = prepared.payload
            errorText = prepared.problem
        }
    }

    private func statusBinding(_ entry: BookEntry) -> Binding<ReadingStatus> {
        Binding(get: { entry.book.status }, set: { status in
            Task { errorText = await app.updateBook(entry) { $0.settingStatus(status, now: Date()) } }
        })
    }

    @ViewBuilder
    private func fileRow(_ entry: BookEntry) -> some View {
        if app.notDownloaded.contains(entry.id) {
            Label("Not on this phone yet. It downloads when you open it.", systemImage: "icloud.and.arrow.down")
                .font(Typo.ui(13)).foregroundStyle(palette.secondary)
        }
    }
}

private struct RatingStars: View {
    let rating: Int?
    let set: (Int?) -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 0) {
            ForEach(1...5, id: \.self) { star in
                Button {
                    set(rating == star ? nil : star)
                } label: {
                    Image(systemName: star <= (rating ?? 0) ? "star.fill" : "star")
                        .font(.title3)
                        .foregroundStyle(star <= (rating ?? 0) ? palette.accent : palette.secondary)
                        .tapTarget()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(star) star\(star == 1 ? "" : "s")")
                .accessibilityValue(star == rating ? "Selected" : "")
                .accessibilityAddTraits(star == rating ? .isSelected : [])
                .accessibilityIdentifier("rating-\(star)")
            }
        }
    }
}
