import CoreaderKit
import CoreaderUI
import SwiftUI

/// The iPad's Today: the digest, what is due, the review waiting and the threads worth
/// opening. A wide window puts what is due beside the digest instead of under it.
struct HubToday: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var width: CGFloat = 0

    var body: some View {
        let hub = app.hub
        Group {
            if let digest = hub.digest?.value {
                Page(width: 1120) {
                    if width >= 900 {
                        HStack(alignment: .top, spacing: 24) {
                            VStack(spacing: 24) { summary(digest); threads(digest) }
                            VStack(spacing: 24) { review; todos; queue(digest) }.frame(width: 340)
                        }
                    } else {
                        VStack(spacing: 24) { summary(digest); review; todos; threads(digest); queue(digest) }
                    }
                }
            } else if hub.hasLooked, !hub.isSyncing {
                EmptyState(symbol: AppSection.today.symbol, title: "No digest yet",
                           message: "Today's digest appears here once Mastisk has made one and this Mac has reached it.")
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    private func summary(_ digest: HubDigest) -> some View {
        CardSection {
            VStack(alignment: .leading, spacing: 8) {
                Text(digest.date ?? digest.isoDate).font(Typo.display(24, weight: .semibold)).foregroundStyle(palette.ink)
                if let intro = HubRows.digestIntro(digest) {
                    Text(intro).font(Typo.serif(16)).foregroundStyle(palette.secondary).lineSpacing(5)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 4)
            let figures = HubRows.digestFigures(digest)
            if !figures.isEmpty { StatTiles(figures.map { ("\($0.value)", $0.label) }) }
        }
    }

    private var review: some View {
        let due = app.review.due.count
        return CardSection {
            LinkRow(title: due > 0 ? "Review · \(due) due" : "Review", subtitle: due > 0 ? "Recall what you highlighted" : "Clear for today",
                    symbol: AppSection.review.symbol) { app.go(.review) }
        }
    }

    /// What is due today and what is overdue: the top of the To-dos page.
    private var todos: some View {
        let today = TodoDay.string(Date())
        let due = TodoAgenda(app.hub.tasks?.value ?? [], today: today).today
        return CardSection("To-dos today", detail: due.isEmpty ? nil : "\(due.count)") {
            if due.isEmpty { Text("Nothing due today.").font(Typo.ui(13.5)).foregroundStyle(palette.secondary) }
            ForEach(due.prefix(6)) { TodoRow(row: $0, today: today, showsDay: true) }
            LinkRow(title: due.count > 6 ? "All to-dos (\(due.count - 6) more today)" : "All to-dos") { app.go(.todos) }
        }
    }

    private func threads(_ digest: HubDigest) -> some View {
        let rows = HubRows.digestThreads(digest)
        return CardSection(HubRows.digestThreadsHeader(digest)) {
            if rows.isEmpty {
                Text("Nothing has been picked out for today yet.").font(Typo.ui(13.5)).foregroundStyle(palette.secondary)
            }
            ForEach(rows) { row in
                Button { Task { await app.hub.open(article: row.id) } } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.title).font(Typo.display(17, weight: .semibold)).foregroundStyle(palette.accent)
                            .fixedSize(horizontal: false, vertical: true)
                        if !row.preview.isEmpty { Text(row.preview).font(Typo.ui(13.5)).foregroundStyle(palette.secondary).lineSpacing(3).lineLimit(3) }
                        if !row.detail.isEmpty { Text(row.detail).font(Typo.ui(12)).foregroundStyle(palette.tertiary).lineLimit(1) }
                    }
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder private func queue(_ digest: HubDigest) -> some View {
        if !digest.queue.isEmpty {
            CardSection("Queued by agents") {
                ForEach(digest.queue, id: \.self) {
                    Text(MarkdownBlocks.plainText($0)).font(Typo.ui(13)).foregroundStyle(palette.ink).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// A row that leads somewhere: symbol, title, second line, chevron.
struct LinkRow: View {
    let title: String
    var subtitle: String?
    var symbol: String?
    let action: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 16)).foregroundStyle(palette.accent).frame(width: 22).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Typo.ui(13.5, weight: subtitle == nil ? .medium : .regular)).foregroundStyle(subtitle == nil ? palette.accent : palette.ink)
                    if let subtitle { Text(subtitle).font(Typo.ui(12)).foregroundStyle(palette.secondary) }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(palette.tertiary).accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
