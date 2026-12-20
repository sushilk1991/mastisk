import CoreaderKit
import CoreaderUI
import SwiftUI

/// Drafts of X threads Mastisk wrote from the wiki (`/api/tweet-threads`). A draft is only text
/// to copy: nothing is ever posted from here.
struct ThreadsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var threads: [HubTweetThread]?
    @State private var problem: String?
    @State private var composing = false
    @State private var pendingDelete: HubTweetThread?

    var body: some View {
        Group {
            if let threads, !threads.isEmpty {
                List {
                    ForEach(threads) { thread in
                        NavigationLink(value: AppRoute.tweetThread(thread.id)) {
                            ListRow(ThreadText.title(thread), subtitle: subtitle(thread))
                        }
                        .accessibilityIdentifier("thread-row")
                        .swipeActions(allowsFullSwipe: false) {
                            Button("Delete", role: .destructive) { pendingDelete = thread }
                        }
                    }
                }
                .listStyle(.plain)
            } else if let problem {
                EmptyState(symbol: "exclamationmark.triangle", title: "Could not load", message: problem, tone: .problem,
                           actionTitle: "Try again") { Task { await load() } }
            } else if threads == nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                EmptyState(symbol: AppSection.threads.symbol, title: "No threads yet",
                           message: "Mastisk drafts a thread from a page or an idea. Open a page and choose Write a thread, or start one here.",
                           actionTitle: "New thread") { composing = true }
            }
        }
        .background(palette.page)
        .refreshable { await load() }
        .task {
            await load()
            // A draft being written shows up as finished without a pull.
            while !Task.isCancelled, threads?.contains(where: \.isWorking) == true {
                try? await Task.sleep(for: .seconds(3))
                await load()
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { composing = true } label: { Label("New thread", systemImage: "text.badge.plus") }
                    .accessibilityIdentifier("new-thread")
            }
        }
        .sheet(isPresented: $composing) {
            NewThreadSheet { id in app.open(.tweetThread(id), fallback: .threads) }.environment(\.palette, palette)
        }
        .confirmationDialog("Delete this thread?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible, presenting: pendingDelete) { thread in
            Button("Delete thread", role: .destructive) { Task { await delete(thread) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func subtitle(_ thread: HubTweetThread) -> String {
        let age = thread.createdDate.map { HubAge.text(since: $0, now: Date()) }
        return [ThreadText.status(thread), age].compactMap { $0 }.joined(separator: " · ")
    }

    private func load() async {
        guard let hub = app.hub else { return }
        do { threads = try await hub.api.tweetThreads(); problem = nil } catch { if threads == nil { problem = HubErrorText.message(for: error) } }
    }

    private func delete(_ thread: HubTweetThread) async {
        guard let hub = app.hub else { return }
        do {
            try await hub.api.deleteTweetThread(id: thread.id)
            threads?.removeAll { $0.id == thread.id }
        } catch {
            problem = HubErrorText.message(for: error)
        }
    }
}

private enum ThreadText {
    static func title(_ thread: HubTweetThread) -> String {
        let text = thread.title ?? thread.theme
        return text.isEmpty ? "Thread from recent reading" : text
    }

    static func status(_ thread: HubTweetThread) -> String {
        switch thread.status {
        case .done: thread.posts.count == 1 ? "1 post" : "\(thread.posts.count) posts"
        case .failed: "Needs attention"
        case .running, .pending: "Writing"
        }
    }
}

/// What the thread should say; empty lets Mastisk choose from recent reading.
private struct NewThreadSheet: View {
    let started: (Int) -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var theme = ""
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("What do you want to say?", text: $theme, axis: .vertical)
                        .lineLimit(4...10)
                        .onChange(of: theme) { _, text in if text.count > 500 { theme = String(text.prefix(500)) } }
                        .accessibilityIdentifier("thread-theme")
                } footer: {
                    Text("Leave it empty and Mastisk picks an idea from your recent reading. It writes a draft for you to copy; nothing is posted.")
                }
                if let problem { Text(problem).foregroundStyle(palette.danger) }
            }
            .scrollContentBackground(.hidden)
            .background(palette.page)
            .navigationTitle("New thread")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Write") { Task { await start() } }.disabled(busy).accessibilityIdentifier("thread-write")
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func start() async {
        guard let hub = app.hub else { return }
        busy = true
        defer { busy = false }
        do {
            let id = try await hub.api.createTweetThread(theme: theme.trimmingCharacters(in: .whitespacesAndNewlines))
            dismiss()
            started(id)
        } catch {
            problem = HubErrorText.message(for: error)
        }
    }
}

/// One draft: its posts as cards to copy, while it is being written a progress line, and
/// Regenerate. Polls until Mastisk has finished.
struct ThreadDraftView: View {
    let id: Int
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var thread: HubTweetThread?
    @State private var problem: String?
    @State private var copied: Int?
    @State private var confirmingDelete = false

    /// Index of the "all" copy in `copied`.
    private let allPosts = -1

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let thread {
                    Text(ThreadText.title(thread)).font(Typo.display(24, weight: .semibold)).foregroundStyle(palette.ink)
                        .accessibilityAddTraits(.isHeader)
                    content(thread)
                } else if problem == nil {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                }
                if let problem { Text(problem).font(Typo.ui(13)).foregroundStyle(palette.danger) }
            }
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(20)
        }
        .background(palette.page)
        .navigationTitle("Thread")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let thread {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { copy(thread.allText, as: allPosts) } label: { Label("Copy all", systemImage: "doc.on.doc") }
                            .disabled(thread.posts.isEmpty)
                        Button { Task { await regenerate() } } label: { Label("Regenerate", systemImage: "arrow.clockwise") }
                            .disabled(thread.isWorking)
                        Button(role: .destructive) { confirmingDelete = true } label: { Label("Delete", systemImage: "trash") }
                    } label: { Label("More", systemImage: "ellipsis.circle") }
                        .accessibilityIdentifier("thread-menu")
                }
            }
        }
        .task(id: id) {
            await load()
            while !Task.isCancelled, thread?.isWorking == true {
                try? await Task.sleep(for: .seconds(2))
                await load()
            }
        }
        .confirmationDialog("Delete this thread?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete thread", role: .destructive) { Task { await delete() } }
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder private func content(_ thread: HubTweetThread) -> some View {
        if thread.isWorking {
            HStack(spacing: 10) {
                ProgressView()
                Text("Writing the thread. This takes a minute or two.").font(Typo.ui(14)).foregroundStyle(palette.secondary)
            }
            .accessibilityIdentifier("thread-writing")
        } else if thread.status == .failed || thread.posts.isEmpty {
            Text(thread.error ?? "Mastisk could not write this thread.").font(Typo.ui(14)).foregroundStyle(palette.danger)
            Button { Task { await regenerate() } } label: { Label("Try again", systemImage: "arrow.clockwise").frame(minHeight: 44) }
                .buttonStyle(.borderedProminent).tint(palette.accentFill)
        } else {
            Text("A draft to copy. Nothing is posted.").font(Typo.ui(12)).foregroundStyle(palette.tertiary)
            ForEach(Array(thread.posts.enumerated()), id: \.offset) { index, post in
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(post).font(Typo.ui(16)).foregroundStyle(palette.ink).lineSpacing(3).textSelection(.enabled)
                        HStack {
                            Text("\(index + 1) of \(thread.posts.count) \u{00B7} \(post.count) characters").font(Typo.ui(12)).foregroundStyle(palette.tertiary)
                            Spacer()
                            Button { copy(post, as: index) } label: {
                                Label(copied == index ? "Copied" : "Copy", systemImage: copied == index ? "checkmark" : "doc.on.doc")
                                    .font(Typo.ui(14, weight: .medium)).frame(minHeight: 44)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("thread-copy")
                        }
                    }
                }
                .accessibilityElement(children: .contain)
            }
            HStack(spacing: 12) {
                Button { copy(thread.allText, as: allPosts) } label: {
                    Label(copied == allPosts ? "Copied" : "Copy all", systemImage: copied == allPosts ? "checkmark" : "doc.on.doc").frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent).tint(palette.accentFill)
                .accessibilityIdentifier("thread-copy-all")
                Button { Task { await regenerate() } } label: {
                    Label("Regenerate", systemImage: "arrow.clockwise").frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered).tint(palette.accent)
                .accessibilityIdentifier("thread-regenerate")
            }
            sources(thread)
        }
    }

    @ViewBuilder private func sources(_ thread: HubTweetThread) -> some View {
        let listed = thread.sources.compactMap { source in (source.title ?? source.url).map { ($0, source.url.flatMap(URL.init(string:))) } }
        if !listed.isEmpty {
            Text("What it drew on").sectionLabel(palette).padding(.top, 8)
            ForEach(Array(listed.enumerated()), id: \.offset) { _, source in
                if let url = source.1, WebReaderController.mayOpen(url) {
                    Button { app.follow(.web(url)) } label: {
                        Text(source.0).font(Typo.ui(15)).underline().foregroundStyle(palette.accent).multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                } else {
                    Text(source.0).font(Typo.ui(15)).foregroundStyle(palette.secondary).frame(minHeight: 44, alignment: .leading)
                }
            }
        }
    }

    private func copy(_ text: String, as marker: Int) {
        UIPasteboard.general.string = text
        copied = marker
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if copied == marker { copied = nil }
        }
    }

    private func load() async {
        guard let hub = app.hub else { return }
        do {
            thread = try await hub.api.tweetThread(id: id)
            problem = nil
        } catch HubError.http(404, _) {
            problem = "This thread no longer exists."
        } catch {
            if thread == nil { problem = HubErrorText.message(for: error) }
        }
    }

    private func regenerate() async {
        guard let hub = app.hub else { return }
        do {
            try await hub.api.regenerateTweetThread(id: id)
            problem = nil
            await load()
            // The load above may still see "done"; wait for the new run to show.
            while !Task.isCancelled, thread?.isWorking == true {
                try? await Task.sleep(for: .seconds(2))
                await load()
            }
        } catch {
            problem = HubErrorText.message(for: error)
        }
    }

    private func delete() async {
        guard let hub = app.hub else { return }
        do {
            try await hub.api.deleteTweetThread(id: id)
            dismiss()
        } catch {
            problem = HubErrorText.message(for: error)
        }
    }
}
