import CoreaderKit
import CoreaderUI
import SwiftUI

/// The second brain next to the books: Mastisk's digest, wiki, notes and tasks in one
/// full-window screen, reached from the shelf. Cached content shows at once; the footer
/// says what is waiting to be sent and when it last got through.
struct HubView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var showsFailed = false

    private var hub: HubModel { app.hub }

    var body: some View {
        VStack(spacing: 0) {
            header
            if hub.isOffline { OfflineStrip() }
            Group {
                if hub.baseURL == nil && hub.hasLooked {
                    NotConnected()
                } else {
                    switch hub.section {
                    case .today: HubToday()
                    case .articles: HubArticles()
                    case .notes: HubNotes()
                    case .tasks: HubTasks()
                    case .ask: HubAsk()
                    case .mastisk: HubWeb()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if showsFailed, !(hub.failedOperations.isEmpty && hub.waitingOperations.isEmpty) { FailedList() }
            footer
        }
        .background(palette.surface)
        .task {
            // On opening, then slowly while the hub is on screen.
            while !Task.isCancelled {
                await hub.refresh(libraryRoot: app.library.root)
                try? await Task.sleep(for: .seconds(60))
            }
        }
        .onChange(of: hub.failedOperations.isEmpty && hub.waitingOperations.isEmpty) { _, none in if none { showsFailed = false } }
    }

    // MARK: Header

    private var header: some View {
        ZStack {
            HStack(spacing: 26) {
                ForEach(HubModel.Section.allCases) { section in
                    let isOn = hub.section == section
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) { hub.section = section }
                    } label: {
                        Text(section.title)
                            .font(Typo.ui(13, weight: isOn ? .semibold : .regular))
                            .foregroundStyle(isOn ? palette.ink : palette.secondary)
                            .padding(.vertical, 6)
                            .overlay(alignment: .bottom) {
                                Rectangle().fill(isOn ? palette.accent : .clear).frame(height: 1.5).offset(y: 4)
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("\(section.title) (⌘\(section.shortcutNumber))")
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }

            HStack(spacing: 0) {
                Button { app.closeHub() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold))
                        Text("Library").font(Typo.ui(13))
                    }
                    .foregroundStyle(palette.secondary)
                    .padding(.horizontal, 8).frame(height: 30)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Back to the library (⌘[)")
                .padding(.leading, 78)

                Spacer(minLength: 24)

                if hub.isSyncing { ProgressView().controlSize(.small).padding(.trailing, 24) }
            }
        }
        .frame(height: 54)
        .background(palette.surface)
        .overlay(alignment: .bottom) { Rectangle().fill(palette.rule.opacity(0.7)).frame(height: 0.5) }
    }

    // MARK: Footer

    private var footer: some View {
        let status = hub.status
        return HStack(spacing: 14) {
            HStack(spacing: 6) {
                Circle().fill(dotColor).frame(width: 7, height: 7).accessibilityHidden(true)
                Text(connection).font(Typo.ui(12, weight: .medium)).foregroundStyle(palette.secondary)
            }
            if let status {
                Button { withAnimation(.easeOut(duration: 0.15)) { showsFailed.toggle() } } label: {
                    Text("\(status.pendingCount) waiting").font(Typo.ui(12).monospacedDigit()).foregroundStyle(palette.secondary)
                }
                .buttonStyle(.plain)
                .disabled(status.pendingCount == 0)
                .help(status.pendingCount == 0 ? "Nothing is waiting to be sent" : "Show what is waiting to be sent, and why")
                .accessibilityLabel(status.pendingCount == 1 ? "1 change waiting to be sent" : "\(status.pendingCount) changes waiting to be sent")
                .accessibilityValue(status.pendingCount > 0 ? (showsFailed ? "Shown" : "Hidden") : "")
                Button { withAnimation(.easeOut(duration: 0.15)) { showsFailed.toggle() } } label: {
                    HStack(spacing: 3) {
                        Text("\(status.failedCount) failed").font(Typo.ui(12, weight: status.failedCount > 0 ? .semibold : .regular).monospacedDigit())
                        if status.failedCount > 0 { Image(systemName: showsFailed ? "chevron.down" : "chevron.up").font(.system(size: 8, weight: .bold)) }
                    }
                    .foregroundStyle(status.failedCount > 0 ? palette.danger : palette.secondary)
                }
                .buttonStyle(.plain)
                .disabled(status.failedCount == 0)
                .help(status.failedCount == 0 ? "Nothing failed" : "Show what Mastisk refused, to retry or discard")
                .accessibilityLabel(status.failedCount == 1 ? "1 failed operation" : "\(status.failedCount) failed operations")
                .accessibilityValue(status.failedCount > 0 ? (showsFailed ? "Shown" : "Hidden") : "")
            }
            Spacer()
            if let last = hub.lastSynced {
                HStack(spacing: 3) {
                    Text(hub.isOffline ? "Last synced" : "Synced").foregroundStyle(palette.secondary)
                    AgoText(date: last).foregroundStyle(palette.secondary)
                }
                .font(Typo.ui(12))
                .accessibilityElement(children: .combine)
            } else if hub.baseURL != nil {
                Text("Not synced yet").font(Typo.ui(12)).foregroundStyle(palette.secondary)
            }
            Button {
                Task { await hub.refresh(libraryRoot: app.library.root) }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 10, weight: .semibold))
                    Text("Sync Now").font(Typo.ui(12, weight: .medium))
                }
                .foregroundStyle(palette.ink)
                .padding(.horizontal, 10).frame(height: 24)
                .background(palette.raised, in: Capsule())
                .overlay(Capsule().strokeBorder(palette.rule, lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .disabled(hub.isSyncing)
            .help("Send what is waiting and refresh everything (⌘R)")
        }
        .padding(.horizontal, 24)
        .frame(height: 38)
        .background(palette.surface)
        .overlay(alignment: .top) { Rectangle().fill(palette.rule.opacity(0.7)).frame(height: 0.5) }
    }

    private var dotColor: Color {
        if hub.isConnected { return Color(hex: 0x5E9B63) }
        return hub.isOffline || hub.baseURL == nil ? palette.danger : palette.tertiary
    }

    private var connection: String {
        if hub.baseURL == nil { return hub.hasLooked ? "Not connected" : "Looking for Mastisk…" }
        if hub.isConnected { return hub.hostName ?? "Connected" }
        return hub.isOffline ? "Offline" : "Connecting…"
    }
}

// MARK: - Pieces shared by the sections

/// A scrolling page with a centred column.
struct HubPage<Content: View>: View {
    var width: CGFloat = 720
    /// A conversation grows downward: stay at the newest end.
    var followsEnd = false
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            content
                .frame(maxWidth: width, alignment: .leading)
                .padding(.horizontal, 40)
                .padding(.top, 34)
                .padding(.bottom, 56)
                .frame(maxWidth: .infinity)
        }
        .scrollContentBackground(.hidden)
        .defaultScrollAnchor(followsEnd ? .bottom : .top)
    }
}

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
    let fetchedAt: Date?
    let isOffline: Bool
    @Environment(\.palette) private var palette

    var body: some View {
        if let fetchedAt {
            HStack(spacing: 3) {
                Text(isOffline ? "Saved copy from" : "Updated")
                AgoText(date: fetchedAt)
            }
            .font(Typo.ui(11.5))
            .foregroundStyle(isOffline ? palette.accent : palette.tertiary)
        }
    }
}

private struct OfflineStrip: View {
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "wifi.slash").font(.system(size: 11, weight: .medium)).foregroundStyle(palette.accent).accessibilityHidden(true)
            Text("Mastisk cannot be reached. You are seeing what was saved on this Mac; notes and tasks you add are kept and sent when it is back.")
                .font(Typo.ui(12)).foregroundStyle(palette.ink)
        }
        .padding(.horizontal, 24).padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.accent.opacity(0.08))
        .overlay(alignment: .bottom) { Rectangle().fill(palette.rule.opacity(0.7)).frame(height: 0.5) }
    }
}

/// No Mastisk was found and nothing is saved from an earlier one.
struct NotConnected: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "brain").font(.system(size: 30, weight: .light)).foregroundStyle(palette.tertiary).accessibilityHidden(true)
            Text("Mastisk is not connected").font(Typo.display(22)).foregroundStyle(palette.ink)
            Text("Coreader looks for Mastisk on this Mac and on the other machines on your Tailscale network.\nStart Mastisk or turn Tailscale on, then try again. Nothing here is lost: reading works as before.")
                .font(Typo.ui(13)).foregroundStyle(palette.secondary)
                .multilineTextAlignment(.center).lineSpacing(4)
            Button("Look again") { Task { await app.hub.refresh(libraryRoot: app.library.root) } }
                .buttonStyle(.plain)
                .font(Typo.ui(13, weight: .medium)).foregroundStyle(palette.accent)
                .padding(.top, 6)
                .disabled(app.hub.isSyncing)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Writes that are still waiting, and writes Mastisk refused, each with its reason. A waiting
/// one can be discarded (the first in line holds up the rest if Mastisk keeps failing on it);
/// a refused one can be tried again or discarded.
private struct FailedList: View {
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
                Text("Waiting to send (saved on this Mac)").sectionLabel(palette).padding(.bottom, 8)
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
                Text("Could not be sent").sectionLabel(palette).padding(.bottom, 8).padding(.top, hub.waitingOperations.isEmpty ? 0 : 10)
                ForEach(hub.failedOperations) { failure in
                    let what = Self.describe(failure.operation.kind, tasks: tasks)
                    row(what, detail: "Mastisk said: \(failure.message) (\(failure.status))") {
                        Button("Retry") { Task { await hub.retry(failure.id) } }.accessibilityLabel("Retry: \(what)")
                        Button("Discard") { discarding = Discarding(id: failure.id, what: what) }.accessibilityLabel("Discard: \(what)")
                    }
                }
            }
        }
        .padding(.horizontal, 24).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.raised)
        .overlay(alignment: .top) { Rectangle().fill(palette.rule.opacity(0.7)).frame(height: 0.5) }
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
