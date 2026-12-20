import CoreaderKit
import CoreaderUI
import SwiftUI

/// One digest thread: its title opens the page, and each page it links to is a row of its own.
/// Shared by Today and the earlier-digest screen.
struct DigestThreadCell: View {
    let row: DigestThreadRow
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { app.open(.article(ArticleRoute(id: row.id, title: row.title))) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(row.title).font(Typo.display(16, weight: .semibold)).foregroundStyle(palette.accent)
                        .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    if !row.preview.isEmpty { Text(row.preview).font(Typo.ui(14)).foregroundStyle(palette.secondary).lines(3) }
                    if !row.detail.isEmpty { Text(row.detail).font(Typo.ui(12)).foregroundStyle(palette.tertiary).lines(1) }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier("digest-thread")
            ForEach(row.links, id: \.self) { title in
                Button { Task { await open(title) } } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "link").font(.caption).accessibilityHidden(true)
                        Text(title).font(Typo.ui(14)).underline().multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(palette.accent)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier("digest-link")
            }
        }
        // Several buttons in one list row: each takes its own tap, not the row's.
        .buttonStyle(.borderless)
    }

    /// The digest names a linked page by title. Its thread page lists the same pages with their
    /// ids, so that answers exactly. A title that list does not have opens as its slug, and the
    /// page itself looks for it by name or says it is not written yet.
    private func open(_ title: String) async {
        var id: String?
        if let hub = app.hub {
            var related = await hub.cachedArticle(id: row.id)?.value.related ?? []
            id = HubRows.articleID(forTitle: title, in: related)
            if id == nil, let fresh = try? await hub.refreshArticle(id: row.id) {
                related = fresh.value.related
                id = HubRows.articleID(forTitle: title, in: related)
            }
        }
        app.open(.article(ArticleRoute(id: id ?? MarkdownCleaner.slug(title), title: title)))
    }
}
