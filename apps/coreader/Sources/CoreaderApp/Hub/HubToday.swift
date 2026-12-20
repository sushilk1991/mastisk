import CoreaderKit
import CoreaderUI
import SwiftUI

/// The day's digest: what Mastisk read and touched, the threads worth opening, and what
/// the agents have queued.
struct HubToday: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette

    var body: some View {
        let hub = app.hub
        if let snapshot = hub.digest {
            let digest = snapshot.value
            HubPage(width: 1080) {
                HStack(alignment: .top, spacing: 56) {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("Digest").sectionLabel(palette)
                            Spacer()
                            HubStamp(fetchedAt: snapshot.fetchedAt, isOffline: snapshot.isOffline)
                        }
                        .padding(.bottom, 8)
                        Text(digest.date ?? digest.isoDate)
                            .font(Typo.display(34)).foregroundStyle(palette.ink)
                            .padding(.bottom, 14)
                        if let summary = HubRows.digestIntro(digest) {
                            Text(summary)
                                .font(Typo.serif(18, italic: true)).foregroundStyle(palette.secondary)
                                .lineSpacing(6).fixedSize(horizontal: false, vertical: true)
                                .padding(.bottom, 34)
                        }
                        threads(digest)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    aside(digest).frame(width: 250)
                }
            }
        } else if hub.hasLooked, !hub.isSyncing {
            VStack(spacing: 8) {
                Text("No digest yet").font(Typo.display(22)).foregroundStyle(palette.ink)
                Text("Today's digest appears here once Mastisk has made one and this Mac has reached it.")
                    .font(Typo.ui(13)).foregroundStyle(palette.secondary)
            }
        } else {
            ProgressView().controlSize(.small)
        }
    }

    @ViewBuilder
    private func threads(_ digest: HubDigest) -> some View {
        HStack(spacing: 8) {
            Text("Threads").sectionLabel(palette)
            Text("\(digest.threads.count)").font(Typo.ui(11).monospacedDigit()).foregroundStyle(palette.tertiary)
        }
        .padding(.bottom, 4)
        Rectangle().fill(palette.rule).frame(height: 0.5)
        if digest.threads.isEmpty {
            Text("Nothing has been picked out for today yet. The articles are all under Articles.")
                .font(Typo.ui(13)).foregroundStyle(palette.secondary).padding(.vertical, 18)
        }
        ForEach(Array(digest.threads.enumerated()), id: \.element.id) { index, thread in
            Button { Task { await app.hub.open(article: thread.articleID) } } label: {
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    Text("\(index + 1)").font(Typo.display(15)).foregroundStyle(palette.tertiary).frame(width: 18, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(thread.title).font(Typo.display(21)).foregroundStyle(palette.ink).multilineTextAlignment(.leading)
                        if let body = thread.body, !body.isEmpty {
                            Text(HubText.plain(body)).font(Typo.ui(13.5)).foregroundStyle(palette.secondary)
                                .lineSpacing(3).lineLimit(3).multilineTextAlignment(.leading)
                        }
                        if let sources = thread.sources, sources > 0 {
                            Text("\(sources) \(sources == 1 ? "source" : "sources")").font(Typo.ui(11.5)).foregroundStyle(palette.tertiary)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 16)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Rectangle().fill(palette.rule.opacity(0.7)).frame(height: 0.5)
        }
    }

    private func aside(_ digest: HubDigest) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("At a glance").sectionLabel(palette).padding(.bottom, 10)
            ForEach(Array(HubRows.digestFigures(digest).enumerated()), id: \.offset) { _, counter in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("\(counter.value)").font(Typo.display(26)).foregroundStyle(palette.ink).monospacedDigit()
                        .frame(minWidth: 40, alignment: .trailing)
                    Text(counter.label).font(Typo.ui(12.5)).foregroundStyle(palette.secondary)
                }
                .padding(.vertical, 6)
            }
            if !digest.queue.isEmpty {
                Text("Queued by agents").sectionLabel(palette).padding(.top, 28).padding(.bottom, 10)
                ForEach(Array(digest.queue.enumerated()), id: \.offset) { _, title in
                    Text(title).font(Typo.ui(12.5)).foregroundStyle(palette.secondary).lineSpacing(2)
                        .padding(.vertical, 4)
                }
            }
        }
        .padding(.top, 4)
    }
}
