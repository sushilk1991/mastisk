import CoreaderKit
import CoreaderUI
import SwiftUI

enum GraphSource: String, CaseIterable, Identifiable {
    case wiki = "Wiki"
    case books = "My books"
    var id: String { rawValue }
}

/// What the map opens on.
private enum GraphStart: String, CaseIterable {
    case hubs = "Top hubs"
    case recent = "Recent"
}

/// The Graph section: a neighbourhood of the wiki (or of the local books, notes and ideas) as a
/// live map. It opens on the best-linked pages, not all 23,000: drag a page and its neighbours
/// follow, tap one to light its links and read about it, tap twice to move there, and ask for
/// more when you want it (`GraphCanvas`, `GraphExplorer`).
struct GraphScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var source: GraphSource { app.graphSource }
    @State private var kinds: Set<Int> = []
    @State private var map = GraphMapModel()
    @State private var start = GraphStart.hubs
    @State private var query = ""
    @State private var isSearching = false
    /// The graph the map was built from: (source, generation).
    @State private var attached: String?
    /// A page another screen asked to see, waiting for the graph.
    @State private var pendingShow: String?

    private var loaded: GraphStore.Loaded { source == .wiki ? app.graphStore.wiki : app.graphStore.books }
    private var data: GraphData? { loaded.data }
    private var selected: Int? { map.selected }
    /// The detail pane's width: an iPad in portrait has the sidebar open and no room for a side panel.
    @State private var paneWidth: CGFloat = 0
    private var isRegular: Bool { sizeClass == .regular && paneWidth >= 760 }

    var body: some View {
        @Bindable var app = app
        Group {
            if isRegular {
                HStack(spacing: 0) {
                    stage
                    Divider()
                    inspector.frame(width: 340).accessibilityIdentifier("graph-inspector")
                }
            } else {
                stage
            }
        }
        .background(palette.page)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { paneWidth = $0 }
        .navigationTitle("Graph")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Graph", selection: $app.graphSource) {
                    ForEach(GraphSource.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 210)
                .accessibilityIdentifier("graph-source")
            }
        }
        .searchable(text: $query, isPresented: $isSearching, prompt: source == .wiki ? "Find a page" : "Find a book, passage or idea")
        .searchSuggestions { suggestions }
        .onSubmit(of: .search) { if let first = data?.search(query, limit: 1).first { reveal(first) } }
        .task(id: source) { await load() }
        .onChange(of: loaded.generation) { _, _ in attachIfNeeded() }
        .onChange(of: source) { _, _ in attachIfNeeded() }
        .onChange(of: app.libraryTick) { _, _ in if source == .books { Task { await load() } } }
        .onChange(of: app.graphFocusID) { _, _ in openRequestedFocus() }
        .onAppear { attachIfNeeded() }
    }

    // MARK: Loading

    private func load() async {
        switch source {
        case .wiki:
            if let hub = app.hub { await app.graphStore.loadWiki(hub) }
        case .books:
            if let writer = app.writer { await app.graphStore.loadBooks(writer, tick: app.libraryTick) }
        }
        attachIfNeeded()
    }

    /// Starts the map over a graph it has not shown yet; a newer copy of the same one keeps its picture.
    private func attachIfNeeded() {
        guard let data, !data.isEmpty else { return }
        let key = "\(source.rawValue)"
        let stamp = "\(key)-\(loaded.generation)"
        guard attached != stamp else { openRequestedFocus(); return }
        let sameSource = attached?.hasPrefix(key + "-") ?? false
        attached = stamp
        if !sameSource { kinds = Set(data.kinds.map(\.id)); start = .hubs }
        map.onDoubleTap = { node in map.showAround(node) }
        map.attach(data, carryOver: sameSource)
        openRequestedFocus()
    }

    /// Another screen ("Show in graph" on an article) asked for a page. Waits for the wiki
    /// to be loaded, then shows that page and its neighbours; a page the graph does not have is dropped.
    private func openRequestedFocus() {
        guard let id = app.graphFocusID else { return }
        if source != .wiki { app.graphSource = .wiki; return }
        guard let data, attached != nil else { return }
        app.graphFocusID = nil
        guard let index = data.index(of: id) else { return }
        kinds = Set(data.kinds.map(\.id))
        map.setKinds(kinds)
        map.showAround(index)
    }

    // MARK: Stage

    private var look: GraphLook {
        GraphLook(kindColors: (data?.kinds ?? []).map { GraphStyle.color(forKind: $0.name) },
                  ink: palette.ink, page: palette.page, accent: palette.accent)
    }

    private var shown: Int { map.shownCount }
    private var canShowMore: Bool { shown < GraphExplorer.limit && shown < (data?.nodes.count ?? 0) }

    private var stage: some View {
        ZStack {
            if let data, !data.isEmpty {
                GraphCanvas(model: map, look: look, hidden: [])
                    .accessibilityRepresentation { nodeList(data) }
                controls
            } else if loaded.isLoading || (loaded.data == nil && loaded.problem == nil && !needsSetup) {
                VStack(spacing: 10) {
                    ProgressView()
                    Text(source == .wiki ? "Loading the wiki" : "Connecting your notes").font(Typo.ui(14)).foregroundStyle(palette.secondary)
                }
            } else {
                emptyState
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .top, spacing: 0) { if let data, !data.isEmpty { header(data) } }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !isRegular, let data, let selected { selectionCard(data, selected) }
        }
        .clipped()
    }

    /// The two controls the map needs: back to the whole picture, and more pages.
    private var controls: some View {
        HStack(alignment: .bottom) {
            if canShowMore {
                Button { withAnimation(.snappy) { map.grow() } } label: {
                    Label("Show more", systemImage: "plus.circle").font(Typo.ui(14, weight: .semibold))
                        .padding(.horizontal, 14).frame(minHeight: 44)
                        .background(palette.raised.opacity(0.94), in: Capsule())
                        .overlay(Capsule().strokeBorder(palette.rule))
                }
                .foregroundStyle(palette.ink)
                .accessibilityIdentifier("graph-more")
            }
            Spacer()
            Button { map.fit() } label: {
                Image(systemName: "scope").font(.system(size: 16, weight: .semibold)).foregroundStyle(palette.ink)
                    .frame(width: 44, height: 44)
                    .background(palette.raised.opacity(0.94), in: Circle())
                    .overlay(Circle().strokeBorder(palette.rule))
            }
            .accessibilityLabel("Recenter")
            .accessibilityIdentifier("graph-fit")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.horizontal, 12).padding(.bottom, 12)
    }

    private var needsSetup: Bool { source == .wiki && app.hub == nil }

    @ViewBuilder private var emptyState: some View {
        if needsSetup {
            EmptyState(symbol: "network.slash", title: "Mastisk is not set up",
                       message: "Add its address in Settings to see the wiki's graph. My books works without it.")
        } else if let problem = loaded.problem {
            EmptyState(symbol: "exclamationmark.triangle", title: "Could not load the graph", message: problem, tone: .problem)
        } else {
            EmptyState(symbol: AppSection.graph.symbol, title: source == .wiki ? "The wiki is empty" : "No notes to connect yet",
                       message: source == .wiki ? "Pages and their links show up here." : "Highlight across a few books and the ideas they share appear here.")
        }
    }

    // MARK: Header

    /// What is shown and where to start from, then one row that says what the colours are and
    /// hides a kind when tapped.
    private func header(_ data: GraphData) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("\(shown.formatted()) shown").font(Typo.ui(13, weight: .semibold).monospacedDigit()).foregroundStyle(palette.ink)
                    .accessibilityIdentifier("graph-counts")
                Spacer(minLength: 8)
                Menu {
                    ForEach(source == .wiki ? GraphStart.allCases : [.hubs], id: \.self) { option in
                        Button { start = option; begin(option) } label: {
                            if start == option { Label(option.rawValue, systemImage: "checkmark") } else { Text(option.rawValue) }
                        }
                    }
                } label: {
                    Label(start.rawValue, systemImage: "chevron.down").labelStyle(TrailingIcon())
                        .font(Typo.ui(13, weight: .medium)).foregroundStyle(palette.accent).frame(minHeight: 44)
                }
                .accessibilityIdentifier("graph-start")
                Button { withAnimation(.snappy) { map.surprise() } } label: {
                    Image(systemName: "dice").font(.system(size: 17)).foregroundStyle(palette.accent).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Surprise me")
                .accessibilityIdentifier("graph-surprise")
            }
            .padding(.horizontal, 14)
            legend(data)
            Divider()
        }
        .background(palette.page.opacity(0.94))
    }

    private func begin(_ option: GraphStart) {
        switch option {
        case .hubs: map.showHubs()
        case .recent: map.showRecent()
        }
    }

    private func legend(_ data: GraphData) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(data.kinds.filter { $0.count > 0 }) { kind in
                    let on = kinds.contains(kind.id)
                    Button { toggle(kind.id) } label: {
                        HStack(spacing: 5) {
                            Circle().fill(GraphStyle.color(forKind: kind.name)).frame(width: 9, height: 9).opacity(on ? 1 : 0.3)
                            Text(kind.name).font(Typo.ui(12)).foregroundStyle(on ? palette.ink : palette.tertiary)
                                .strikethrough(!on).lineLimit(1)
                        }
                        .padding(.horizontal, 8).frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("\(kind.name), \(kind.count) pages")
                    .accessibilityValue(on ? "shown" : "hidden")
                    .accessibilityHint("Shows or hides this kind")
                }
            }
            .padding(.horizontal, 6)
        }
        .frame(minHeight: 44)
    }

    private struct TrailingIcon: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 4) { configuration.title; configuration.icon.font(.system(size: 10, weight: .bold)) }
        }
    }

    private func toggle(_ kind: Int) {
        var next = kinds
        if next.contains(kind) { next.remove(kind) } else { next.insert(kind) }
        guard !next.isEmpty else { return }
        kinds = next
        map.setKinds(next)
    }

    // MARK: Search and reveal

    @ViewBuilder private var suggestions: some View {
        if let data {
            ForEach(data.search(query, limit: 8), id: \.self) { index in
                Button { reveal(index) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(data.nodes[index].title).lineLimit(2)
                        Text("\(data.kinds[data.nodes[index].kind].name) \u{00B7} \(data.nodes[index].degree) links")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .searchCompletion(data.nodes[index].title)
            }
        }
    }

    /// Flies to a page (showing it, with a few neighbours, when it was not on the map) and selects it.
    private func reveal(_ index: Int) {
        isSearching = false
        query = ""
        guard let data else { return }
        if !kinds.contains(data.nodes[index].kind) { kinds.insert(data.nodes[index].kind); map.setKinds(kinds) }
        map.reveal(index)
    }

    // MARK: Selection

    private func openLabel(_ data: GraphData, _ index: Int) -> (title: String, symbol: String)? {
        switch source {
        case .wiki: ("Open", "doc.text")
        case .books:
            switch data.kinds[data.nodes[index].kind].name {
            case "Books": ("Open book", "book")
            case "Passages": ("Open in book", "book")
            default: nil
            }
        }
    }

    @ViewBuilder private func openButton(_ data: GraphData, _ index: Int) -> some View {
        let node = data.nodes[index]
        if let label = openLabel(data, index) {
            switch source {
            case .wiki:
                NavigationLink(value: AppRoute.article(ArticleRoute(id: node.id, title: node.title))) {
                    Label(label.title, systemImage: label.symbol).frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.borderedProminent).tint(palette.accentFill)
                .accessibilityIdentifier("graph-open")
            case .books:
                if data.kinds[node.kind].name == "Books" {
                    NavigationLink(value: AppRoute.book(node.id)) {
                        Label(label.title, systemImage: label.symbol).frame(maxWidth: .infinity, minHeight: 32)
                    }
                    .buttonStyle(.borderedProminent).tint(palette.accentFill)
                    .accessibilityIdentifier("graph-open")
                } else {
                    Button {
                        let owner = data.neighbours(of: index).first { data.kinds[data.nodes[$0].kind].name == "Books" }
                        if let owner, let entry = app.entry(id: data.nodes[owner].id) {
                            app.open(entry, link: .annotation(bookID: entry.id, annotationID: node.id))
                        }
                    } label: { Label(label.title, systemImage: label.symbol).frame(maxWidth: .infinity, minHeight: 32) }
                        .buttonStyle(.borderedProminent).tint(palette.accentFill)
                        .accessibilityIdentifier("graph-open")
                }
            }
        }
    }

    /// Brings in more of what this page links to; says so when everything is already shown.
    private func expandButton(_ data: GraphData, _ index: Int) -> some View {
        _ = map.shownCount
        let more = data.neighbours(of: index).filter { kinds.contains(data.nodes[$0].kind) && !(map.explorer?.contains($0) ?? false) }.count
        return Button { withAnimation(.snappy) { map.expand(index) } } label: {
            Label(more > 0 ? "Expand (\(more))" : "All shown", systemImage: "arrow.up.left.and.arrow.down.right")
                .frame(maxWidth: .infinity, minHeight: 32)
        }
        .buttonStyle(.bordered).tint(palette.accent)
        .disabled(more == 0)
        .accessibilityIdentifier("graph-expand")
    }

    private func selectionCard(_ data: GraphData, _ index: Int) -> some View {
        let node = data.nodes[index]
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(node.title).font(Typo.display(17, weight: .semibold)).foregroundStyle(palette.ink).lineLimit(3)
                        .accessibilityIdentifier("graph-card-title")
                    nodeFacts(data, index)
                }
                Spacer(minLength: 8)
                Button { map.deselect() } label: {
                    Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(palette.tertiary).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Clear selection")
            }
            HStack(spacing: 10) {
                openButton(data, index)
                expandButton(data, index)
            }
        }
        .padding(14)
        .background(palette.raised, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 10, y: 2)
        .padding(.horizontal, 12).padding(.bottom, 8)
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .accessibilityElement(children: .contain)
    }

    private func nodeFacts(_ data: GraphData, _ index: Int) -> some View {
        let node = data.nodes[index]
        let kind = data.kinds[node.kind]
        return HStack(spacing: 6) {
            Circle().fill(GraphStyle.color(forKind: kind.name)).frame(width: 9, height: 9).accessibilityHidden(true)
            Text("\(kind.name) · \(node.degree) \(node.degree == 1 ? "link" : "links")")
                .font(Typo.ui(13)).foregroundStyle(palette.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: iPad inspector

    private var inspector: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let data, !data.isEmpty {
                    if let selected {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(data.nodes[selected].title).font(Typo.display(22, weight: .semibold)).foregroundStyle(palette.ink)
                                .accessibilityIdentifier("graph-card-title")
                            nodeFacts(data, selected)
                            HStack(spacing: 10) { openButton(data, selected); expandButton(data, selected) }
                        }
                        connected(data, selected)
                    } else {
                        summary(data)
                    }
                } else {
                    Text("Select a node to see what it links to.").font(Typo.ui(14)).foregroundStyle(palette.secondary)
                }
            }
            .padding(20)
        }
        .background(palette.surface)
    }

    private func summary(_ data: GraphData) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(source == .wiki ? "Wiki" : "My books").font(Typo.display(22, weight: .semibold)).foregroundStyle(palette.ink)
            Text("\(shown) shown of \(data.nodes.count.formatted()) pages · \(data.edgeCount.formatted()) links").font(Typo.ui(14)).foregroundStyle(palette.secondary)
            Text("Tap a page to see what it links to. Tap twice to move there. Drag a page to pull its neighbours.")
                .font(Typo.ui(13)).foregroundStyle(palette.tertiary)
            ForEach(data.kinds) { kind in
                HStack(spacing: 8) {
                    Circle().fill(GraphStyle.color(forKind: kind.name)).frame(width: 10, height: 10)
                    Text(kind.name).font(Typo.ui(14)).foregroundStyle(palette.ink)
                    Spacer()
                    Text(kind.count.formatted()).font(Typo.ui(14).monospacedDigit()).foregroundStyle(palette.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func connected(_ data: GraphData, _ index: Int) -> some View {
        let near = data.neighbours(of: index).sorted { (data.nodes[$0].degree, data.nodes[$1].title) > (data.nodes[$1].degree, data.nodes[$0].title) }
        return VStack(alignment: .leading, spacing: 4) {
            Text("Connected (\(near.count))").sectionLabel(palette)
            ForEach(near.prefix(40), id: \.self) { other in
                Button { reveal(other) } label: {
                    HStack(spacing: 8) {
                        Circle().fill(GraphStyle.color(forKind: data.kinds[data.nodes[other].kind].name)).frame(width: 9, height: 9)
                        Text(data.nodes[other].title).font(Typo.ui(14)).foregroundStyle(palette.ink).lineLimit(2).multilineTextAlignment(.leading)
                        Spacer(minLength: 4)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Divider()
            }
            if near.count > 40 { Text("and \(near.count - 40) more").font(Typo.ui(12)).foregroundStyle(palette.tertiary) }
        }
    }

    // MARK: VoiceOver

    /// What VoiceOver gets instead of the picture: the pages on the map, best linked first.
    private func nodeList(_ data: GraphData) -> some View {
        _ = map.shownCount
        let shownNodes = (map.explorer?.members ?? []).sorted { data.nodes[$0].degree > data.nodes[$1].degree }
        return List {
            ForEach(shownNodes.prefix(60), id: \.self) { index in
                Button { map.select(index) } label: {
                    Text("\(data.nodes[index].title), \(data.kinds[data.nodes[index].kind].name), \(data.nodes[index].degree) links")
                }
                .accessibilityAddTraits(selected == index ? .isSelected : [])
            }
        }
    }
}
