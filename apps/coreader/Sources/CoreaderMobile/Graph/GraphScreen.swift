import CoreaderKit
import CoreaderUI
import SwiftUI

enum GraphSource: String, CaseIterable, Identifiable {
    case wiki = "Wiki"
    case books = "My books"
    var id: String { rawValue }
}

/// The Graph section: the wiki's pages and links, or the local books, notes and ideas, as a
/// map to pinch, pan and tap. Every page and link is drawn (`GraphMapSurface`, on the GPU), laid out
/// once off the main actor and kept on disk.
struct GraphScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.colorScheme) private var colorScheme

    private var source: GraphSource { app.graphSource }
    @State private var kinds: Set<Int> = []
    @State private var controller = GraphMapController()
    /// Index into the whole graph of the selected node.
    @State private var selected: Int?
    /// The page whose neighbourhood is on screen, nil for the overview.
    @State private var focused: Int?
    @State private var query = ""
    @State private var isSearching = false
    @State private var matches: [Int] = []
    @State private var openedAt = CACurrentMediaTime()
    /// A page to bring into view as soon as the map is on screen.
    @State private var pendingShow: Int?

    private var loaded: GraphStore.Loaded { source == .wiki ? app.graphStore.wiki : app.graphStore.books }
    private var data: GraphData? { loaded.data }
    private var scene: GraphMapScene? { loaded.sceneGeneration == loaded.generation ? loaded.scene : nil }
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
        .onChange(of: query) { _, text in matches = data?.search(text, limit: 300) ?? [] }
        .task(id: source) { openedAt = CACurrentMediaTime(); await load() }
        .onChange(of: source) { _, _ in resetForSource() }
        .onChange(of: loaded.generation) { _, _ in resetForSource(); Task { await prepare() } }
        .onChange(of: app.libraryTick) { _, _ in if source == .books { Task { await load() } } }
        .onChange(of: app.graphFocusID) { _, _ in openRequestedFocus() }
        .onAppear { if !openRequestedFocus(), kinds.isEmpty, data != nil { resetForSource() } }
        .onChange(of: scene != nil) { _, ready in if ready { showPending() } }
    }

    // MARK: Loading

    private func load() async {
        switch source {
        case .wiki:
            if let file = GraphBench.fileURL { await app.graphStore.loadWikiFile(file) } else if let hub = app.hub { await app.graphStore.loadWiki(hub) }
        case .books:
            if let writer = app.writer { await app.graphStore.loadBooks(writer, tick: app.libraryTick) }
        }
        await prepare()
    }

    /// Lays the loaded graph out for the map (from the saved layout when there is one).
    private func prepare() async {
        await app.graphStore.prepareMap(wiki: source == .wiki)
        if GraphBench.isRequested, source == .wiki { await GraphBench.run(controller: controller, openedAt: openedAt, loaded: { loaded }) }
    }

    /// A new source or new data: all kinds on, back to the overview (or to the page another
    /// screen asked to see).
    private func resetForSource() {
        selected = nil
        focused = nil
        matches = []
        kinds = Set(data?.kinds.map(\.id) ?? [])
        openRequestedFocus()
    }

    /// Another screen ("Show in graph" on an article) asked for a page. Waits for the wiki
    /// to be loaded, then selects that page and brings its neighbourhood into view; a page the
    /// graph does not have is dropped.
    @discardableResult
    private func openRequestedFocus() -> Bool {
        guard let id = app.graphFocusID else { return false }
        if source != .wiki { app.graphSource = .wiki; return true }
        guard let data else { return false }
        app.graphFocusID = nil
        guard let index = data.index(of: id) else { return false }
        kinds = Set(data.kinds.map(\.id))
        selected = index
        focused = index
        pendingShow = index
        if scene != nil { showPending() }
        return true
    }

    private func showPending() {
        guard let index = pendingShow, let data else { return }
        pendingShow = nil
        Task { @MainActor in
            await Task.yield()
            controller.show([index] + data.neighbours(of: index))
        }
    }

    // MARK: Stage

    private var kindMask: UInt32 { kinds.reduce(0) { $0 | (1 << UInt32($1)) } }

    private var neighboursOfSelection: [Int] {
        guard let data, let selected else { return [] }
        return data.neighbours(of: selected)
    }

    private var mapState: GraphMapState {
        let accent = rgba(palette.accent)
        let lit = selected != nil ? neighboursOfSelection : matches
        return GraphMapState(kindMask: kindMask, selected: selected, lit: lit, dimOthers: selected != nil || !matches.isEmpty,
                             look: GraphLook(kindColors: (data?.kinds ?? []).map { rgba(GraphStyle.color(forKind: $0.name)) },
                                             edge: rgba(palette.secondary, alpha: colorScheme == .dark ? 0.06 : 0.05),
                                             accent: accent, ink: rgba(palette.ink), page: rgba(palette.page)))
    }

    private func rgba(_ color: Color, alpha: Float? = nil) -> SIMD4<Float> {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        return SIMD4(Float(r), Float(g), Float(b), alpha ?? Float(a))
    }

    private var stage: some View {
        ZStack {
            if let data, !data.isEmpty, let scene {
                GraphMapSurface(data: data, scene: scene, generation: loaded.sceneGeneration * 2 + (source == .wiki ? 0 : 1),
                         state: mapState, controller: controller)
                    .accessibilityRepresentation { nodeList(data, scene) }
                    .onAppear(perform: connectController)
                zoomControls
            } else if let data, !data.isEmpty {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Arranging \(data.nodes.count.formatted()) pages").font(Typo.ui(14)).foregroundStyle(palette.secondary)
                    Text("The first time only. The map is kept for next time.").font(Typo.ui(12)).foregroundStyle(palette.tertiary)
                }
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
        .safeAreaInset(edge: .top, spacing: 0) { if let data, !data.isEmpty { filterBar(data) } }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !isRegular, let data, let selected { selectionCard(data, selected) }
        }
        .clipped()
    }

    private func connectController() {
        controller.onSelect = { index in
            selected = index
            if index == nil { focused = nil }
        }
        controller.onFocus = { index in focus(on: index) }
    }

    private var zoomControls: some View {
        VStack(spacing: 8) {
            ForEach([("plus", "Zoom in", 1.6), ("minus", "Zoom out", 1 / 1.6)], id: \.1) { symbol, label, factor in
                Button { controller.zoom(by: factor) } label: { controlGlyph(symbol) }
                    .accessibilityLabel(label)
            }
            Button { overview() } label: { controlGlyph("arrow.up.left.and.down.right.magnifyingglass") }
                .accessibilityLabel("Fit the whole graph")
                .accessibilityIdentifier("graph-fit")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .padding(.trailing, 10).padding(.top, 62)
    }

    private func controlGlyph(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: 16, weight: .semibold)).foregroundStyle(palette.ink)
            .frame(width: 44, height: 44)
            .background(palette.raised.opacity(0.92), in: Circle())
            .overlay(Circle().strokeBorder(palette.rule))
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

    // MARK: Filters

    private func filterBar(_ data: GraphData) -> some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if focused != nil {
                        Button { overview() } label: { Chip("Overview", symbol: "chevron.backward") }
                            .accessibilityIdentifier("graph-overview")
                    }
                    ForEach(data.kinds.filter { $0.count > 0 }) { kind in
                        let on = kinds.contains(kind.id)
                        Button { toggle(kind.id) } label: {
                            FilterChip(kind.name, count: kind.count, tint: GraphStyle.color(forKind: kind.name), isOn: on)
                        }
                        .frame(minHeight: 44)
                        .accessibilityLabel("\(kind.name), \(kind.count) pages")
                        .accessibilityValue(on ? "shown" : "hidden")
                        .accessibilityHint("Shows or hides this kind")
                    }
                }
                .padding(.horizontal, 12)
            }
            Text("\(data.nodes.count.formatted()) pages · \(data.edgeCount.formatted()) links")
                .font(Typo.ui(12).monospacedDigit()).foregroundStyle(palette.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.bottom, 6)
                .accessibilityIdentifier("graph-counts")
            Divider()
        }
        .background(palette.page.opacity(0.94))
    }

    private func toggle(_ kind: Int) {
        var next = kinds
        if next.contains(kind) { next.remove(kind) } else { next.insert(kind) }
        guard !next.isEmpty else { return }
        kinds = next
        // A kind switched off takes its page out of the selection too.
        if let selected, let data, !next.contains(data.nodes[selected].kind) { self.selected = nil; focused = nil }
    }

    /// Back to the whole graph, nothing selected.
    private func overview() {
        selected = nil
        focused = nil
        controller.fit()
    }

    /// A page and what it links to, brought into view, the rest faded.
    private func focus(on index: Int) {
        guard let data else { return }
        selected = index
        focused = index
        controller.show([index] + data.neighbours(of: index))
    }

    // MARK: Search and reveal

    @ViewBuilder private var suggestions: some View {
        if let data {
            ForEach(data.search(query, limit: 8), id: \.self) { index in
                Button { reveal(index) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(data.nodes[index].title).lineLimit(2)
                        Text("\(data.kinds[data.nodes[index].kind].name) · \(data.nodes[index].degree) links")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .searchCompletion(data.nodes[index].title)
            }
        }
    }

    /// Selects a node and brings it to the middle, zoomed in enough to read around it.
    private func reveal(_ index: Int) {
        isSearching = false
        query = ""
        guard let data else { return }
        if !kinds.contains(data.nodes[index].kind) { kinds.insert(data.nodes[index].kind) }
        selected = index
        controller.center(on: index)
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

    private func focusButton(_ index: Int) -> some View {
        Button { focus(on: index) } label: {
            Label("Neighbours", systemImage: "scope").frame(maxWidth: .infinity, minHeight: 32)
        }
        .buttonStyle(.bordered).tint(palette.accent)
        .disabled(focused == index)
        .accessibilityIdentifier("graph-focus")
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
                Button { selected = nil } label: {
                    Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(palette.tertiary).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Clear selection")
            }
            HStack(spacing: 10) {
                openButton(data, index)
                focusButton(index)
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
                            HStack(spacing: 10) { openButton(data, selected); focusButton(selected) }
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
            Text("\(data.nodes.count.formatted()) nodes · \(data.edgeCount.formatted()) links").font(Typo.ui(14)).foregroundStyle(palette.secondary)
            Text("Tap a page to see what it links to. Double tap to bring its neighbours into view.")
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

    /// What VoiceOver gets instead of the picture: the best-linked nodes as a list.
    private func nodeList(_ data: GraphData, _ scene: GraphMapScene) -> some View {
        List {
            ForEach(scene.labelOrder.lazy.map(Int.init).filter { kinds.contains(data.nodes[$0].kind) }.prefix(60).map { $0 }, id: \.self) { index in
                Button { selected = index } label: {
                    Text("\(data.nodes[index].title), \(data.kinds[data.nodes[index].kind].name), \(data.nodes[index].degree) links")
                }
                .accessibilityAddTraits(selected == index ? .isSelected : [])
            }
        }
    }
}
