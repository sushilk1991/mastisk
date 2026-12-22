import CoreaderKit
import CoreaderUI
import SwiftUI

/// One section of Mastisk. Saved content shows at once; the sidebar says what is waiting to be
/// sent and when Mastisk was last reached. A section with no native Mac page shows that page of
/// Mastisk's own web app.
struct HubView: View {
    let section: AppSection
    @Environment(AppModel.self) private var app

    var body: some View {
        let hub = app.hub
        VStack(spacing: 0) {
            PageBar(title: section.title) {
                switch section {
                case .today: HubStamp(hub.digest)
                case .articles: HubStamp(hub.articles)
                case .notes: HubStamp(hub.notes)
                case .todos: HubStamp(hub.tasks)
                case .ask: if let session = hub.ask { ConversationMenu(session: session) }
                default: EmptyView()
                }
            }
            if hub.isOffline { OfflineStrip() }
            Group {
                if hub.baseURL == nil && hub.hasLooked {
                    EmptyState(symbol: "brain", title: "Mastisk is not connected",
                               message: "Coreader looks for Mastisk on this Mac and on the other machines on your Tailscale network. Start Mastisk or turn Tailscale on, then look again. Reading works as before.",
                               actionTitle: "Look again") { Task { await hub.refresh(libraryRoot: app.library.root) } }
                        .frame(maxWidth: 520)
                } else {
                    switch section {
                    case .today: HubToday()
                    case .articles: HubArticles()
                    case .notes: HubNotes()
                    case .todos: HubTasks()
                    case .ask: HubAsk()
                    default: HubWeb(section: section).id(section)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - Pieces shared by the sections

/// "5 minutes ago", kept current.
struct AgoText: View {
    let date: Date
    var body: some View {
        TimelineView(.periodic(from: .now, by: 20)) { _ in
            Text(date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)))
        }
    }
}

/// When a list was last fetched, and that it is a saved copy when Mastisk is out of reach.
struct HubStamp: View {
    private let fetchedAt: Date?
    private let isOffline: Bool
    @Environment(\.palette) private var palette

    init<Value>(_ snapshot: HubSnapshot<Value>?) {
        fetchedAt = snapshot?.fetchedAt
        isOffline = snapshot?.isOffline ?? false
    }

    var body: some View {
        if let fetchedAt {
            HStack(spacing: 3) {
                Text(isOffline ? "Saved copy from" : "Updated")
                AgoText(date: fetchedAt)
            }
            .font(Typo.ui(12))
            .foregroundStyle(isOffline ? palette.accent : palette.tertiary)
        }
    }
}

private struct OfflineStrip: View {
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "wifi.slash").font(.system(size: 11, weight: .medium)).foregroundStyle(palette.accent).accessibilityHidden(true)
            Text("Mastisk cannot be reached. You are seeing what was saved on this Mac; notes and to-dos you add are kept and sent when it is back.")
                .font(Typo.ui(12)).foregroundStyle(palette.ink)
        }
        .padding(.horizontal, Shell.margin).padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.accent.opacity(0.08))
        .overlay(alignment: .bottom) { Hairline() }
    }
}

/// Writes that are still waiting, and writes Mastisk refused, each with its reason. A waiting
/// one can be discarded (the first in line holds up the rest if Mastisk keeps failing on it);
/// a refused one can be tried again or discarded.
struct FailedList: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var discarding: Discarding?

    private struct Discarding { let id: String; let what: String }
    /// The head of the line is the one that matters; a long offline queue is not all listed.
    private static let waitingShown = 5

    var body: some View {
        let hub = app.hub
        let tasks = hub.tasks?.value ?? []
        VStack(alignment: .leading, spacing: 0) {
            if !hub.waitingOperations.isEmpty {
                Text("Waiting to send (saved on this Mac)").groupHeading(palette).padding(.bottom, 8)
                ForEach(hub.waitingOperations.prefix(Self.waitingShown)) { operation in
                    let what = Self.describe(operation.kind, tasks: tasks)
                    row(what, detail: Self.waitingDetail(operation)) {
                        Button("Discard") { discarding = Discarding(id: operation.id, what: what) }.accessibilityLabel("Discard: \(what)")
                    }
                }
                if hub.waitingOperations.count > Self.waitingShown {
                    Text("And \(hub.waitingOperations.count - Self.waitingShown) more behind these.")
                        .font(Typo.ui(11.5)).foregroundStyle(palette.secondary).padding(.vertical, 4)
                }
            }
            if !hub.failedOperations.isEmpty {
                Text("Could not be sent").groupHeading(palette).padding(.bottom, 8).padding(.top, hub.waitingOperations.isEmpty ? 0 : 10)
                ForEach(hub.failedOperations) { failure in
                    let what = Self.describe(failure.operation.kind, tasks: tasks)
                    row(what, detail: "Mastisk said: \(failure.message) (\(failure.status))") {
                        Button("Retry") { Task { await hub.retry(failure.id) } }.accessibilityLabel("Retry: \(what)")
                        Button("Discard") { discarding = Discarding(id: failure.id, what: what) }.accessibilityLabel("Discard: \(what)")
                    }
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.raised)
        .alert("Discard this change?", isPresented: Binding(get: { discarding != nil }, set: { if !$0 { discarding = nil } }), presenting: discarding) { item in
            Button("Discard", role: .destructive) { Task { await hub.discard(item.id) } }
            Button("Keep", role: .cancel) {}
        } message: { item in
            Text("\(item.what) has not reached Mastisk and cannot be brought back.")
        }
    }

    private func row(_ what: String, detail: String, @ViewBuilder actions: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(what).font(Typo.ui(12.5, weight: .medium)).foregroundStyle(palette.ink).lineLimit(1)
                Text(detail).font(Typo.ui(11.5)).foregroundStyle(palette.secondary).lineLimit(2)
            }
            Spacer(minLength: 12)
            actions()
        }
        .buttonStyle(.plain)
        .font(Typo.ui(12, weight: .medium))
        .foregroundStyle(palette.accent)
        .padding(.vertical, 6)
    }

    static func waitingDetail(_ operation: HubOperation) -> String {
        guard operation.attempts > 0 else { return "Not sent yet." }
        let tries = operation.attempts == 1 ? "Tried once" : "Tried \(operation.attempts) times"
        guard let error = operation.lastError, !error.isEmpty else { return "Not sent yet. \(tries)." }
        return "Not sent yet. \(tries); last answer: \(error)"
    }

    static func describe(_ kind: HubOperation.Kind, tasks: [HubTaskRow]) -> String {
        func quote(_ text: String) -> String { "“\(text.count > 70 ? text.prefix(70) + "…" : text)”" }
        func task(_ uid: String) -> String { tasks.first { $0.task.uid == uid }.map { quote($0.task.text) } ?? "a task" }
        switch kind {
        case .createNote(let text): return "Note \(quote(text))"
        case .answerQuestion(_, _, _, let text): return "Answer \(quote(text))"
        case .quickCapture(let text, _): return "Quick capture \(quote(text))"
        case .createTask(let draft): return "New task \(quote(draft.text))"
        case .setTaskChecked(let uid, let checked): return "\(checked ? "Check" : "Uncheck") \(task(uid))"
        case .patchTask(let uid, _): return "Change \(task(uid))"
        case .deleteNote(let id): return "Delete note \(id)"
        case .pinArticle(let id, let pinned): return "\(pinned ? "Pin" : "Unpin") article \(id)"
        case .captureAs(let text, _, _, _): return "Capture \(quote(text))"
        case .reclassify(let itemID, let target): return "File \(itemID) as \(target.rawValue)"
        case .setTaskReminder(let uid, _, let fireAt): return "\(fireAt == nil ? "Remove" : "Set") reminder for \(task(uid))"
        }
    }
}
