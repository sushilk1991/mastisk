import CoreaderKit
import SwiftUI

struct BookDetailView: View {
    let bookID: String
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var availability: FileAvailability = .local
    @State private var errorText: String?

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
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top, spacing: 16) {
                    CoverView(entry: entry, width: 120)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(book.title).font(Typo.display(24, weight: .semibold)).foregroundStyle(palette.ink)
                        if !book.authorLine.isEmpty {
                            Text(book.authorLine).font(Typo.ui(15)).foregroundStyle(palette.secondary)
                        }
                        Text(ProgressText.line(for: book)).font(Typo.ui(13)).foregroundStyle(palette.tertiary)
                            .accessibilityIdentifier("detail-progress")
                        if let year = book.year {
                            Text(String(year)).font(Typo.ui(13)).foregroundStyle(palette.tertiary)
                        }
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
                .controlSize(.large)
                .accessibilityIdentifier("read-button")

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

                if let summary = book.summary, !summary.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("About").sectionLabel(palette)
                        Text(summary).font(Typo.serif(16)).foregroundStyle(palette.ink)
                    }
                }

                if let errorText {
                    Text(errorText).font(Typo.ui(13)).foregroundStyle(palette.danger)
                }
            }
            .padding(20)
        }
        .background(palette.page)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: entry.fileURL) { await watchFile(entry.fileURL) }
    }

    private func statusBinding(_ entry: BookEntry) -> Binding<ReadingStatus> {
        Binding(get: { entry.book.status }, set: { status in
            Task { errorText = await app.updateBook(entry) { $0.settingStatus(status, now: Date()) } }
        })
    }

    @ViewBuilder
    private func fileRow(_ entry: BookEntry) -> some View {
        switch availability {
        case .local:
            EmptyView()
        case .downloading:
            Label("Downloading from iCloud…", systemImage: "icloud.and.arrow.down").font(Typo.ui(13)).foregroundStyle(palette.secondary)
        case .notDownloaded:
            HStack {
                Label("This book is in iCloud, not on your phone yet.", systemImage: "icloud").font(Typo.ui(13)).foregroundStyle(palette.secondary)
                Spacer()
                Button("Download") {
                    CloudFiles.requestDownload(of: entry.fileURL)
                    availability = .downloading
                    Task { await watchFile(entry.fileURL) }
                }
                .buttonStyle(.bordered)
            }
        case .missing:
            Label("The book file is not in the library folder.", systemImage: "exclamationmark.triangle").font(Typo.ui(13)).foregroundStyle(palette.danger)
        }
    }

    /// Follows the file's state until it is on the phone.
    private func watchFile(_ url: URL) async {
        availability = CloudFiles.availability(of: url)
        while availability == .downloading, !Task.isCancelled {
            try? await Task.sleep(for: .seconds(2))
            availability = CloudFiles.availability(of: url)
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
