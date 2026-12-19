import CoreaderKit
import CoreaderUI
import SwiftUI

enum GraphSource: String, CaseIterable, Identifiable {
    case wiki = "Wiki"
    case books = "My books"
    var id: String { rawValue }
}

/// The Graph section: the wiki's pages and links, or the local books, notes and ideas, as a
/// map to pinch, pan and tap. Everything on the map is a `GraphScene` (at most a few hundred
/// nodes, laid out off the main actor) cut out of the whole `GraphData`.
struct GraphScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var source: GraphSource { app.graphSource }
    @State private var kinds: Set<Int> = []
    @State private var scene = GraphScene.empty
    @State private var viewport = GraphViewport()
    /// Index into the whole graph of the selected node.
    @State private var selected: Int?
    /// The page the map is about, nil for the overview.
    @State private var focused: Int?
    @State private var isBuilding = false
    @State private var buildTask: Task<Void, Never>?
    @State private var query = ""
    @State private var isSearching = false
    @State private var stageSize = CGSize(width: 390, height: 600)

    private var loaded: GraphStore.Loaded { source == .wiki ? app.graphStore.wiki : app.graphStore.books }
    private var data: GraphData? { loaded.data }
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
                    inspector.frame(width: 320)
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
        .onChange(of: source) { _, _ in resetForSource() }
        .onChange(of: loaded.generation) { _, _ in resetForSource() }
        .onChange(of: app.libraryTick) { _, _ in if source == .books { Task { await load() } } }
        .onChange(of: app.graphFocusID) { _, _ in openRequestedFocus() }
        .onAppear { if !openRequestedFocus(), scene.nodes.isEmpty, data != nil { resetForSource() } }
        .onDisappear { buildTask?.cancel() }
    }

    // MARK: Loading

    private func load() async {
        switch source {
        case .wiki:
            if let hub = app.hub { await app.graphStore.loadWiki(hub) }
        case .books:
            if let writer = app.writer { await app.graphStore.loadBooks(writer, tick: app.libraryTick) }
        }
    }

    /// A new source or new data: all kinds on, back to the overview (or to the page another
    /// screen asked to see).
    private func resetForSource() {
        selected = nil
        focused = nil
        kinds = Set(data?.kinds.map(\.id) ?? [])
        if !openRequestedFocus() { rebuild(focus: nil) }
    }

    /// Another screen ("Show in graph" on an article) asked for a page. Waits for the wiki
    /// to be loaded, then opens that page's neighbourhood; a page the graph does not have
    /// is dropped.
    @discardableResult
    private func openRequestedFocus() -> Bool {
        guard let id = app.graphFocusID else { return false }
        if source != .wiki { app.graphSource = .wiki; return true }
        guard let data else { return false }
        app.graphFocusID = nil
        guard let index = data.index(of: id) else { return false }
        kinds = Set(data.kinds.map(\.id))
        rebuild(focus: index)
        return true
    }

    private func rebuild(focus: Int?) {
        buildTask?.cancel()
        guard let data else { scene = .empty; return }
        isBuilding = true
        let kinds = kinds
        buildTask = Task {
            let built = await Task.detached(priority: .userInitiated) {
                focus.map { GraphSceneBuilder.focus(data, on: $0, kinds: kinds.union([data.nodes[$0].kind])) }
                    ?? GraphSceneBuilder.overview(data, kinds: kinds)
            }.value
            guard !Task.isCancelled else { return }
            scene = built
            focused = focus
            selected = focus
            viewport = GraphViewport()
            isBuilding = false
        }
    }

    // MARK: Stage

    private var stage: some View {
        ZStack {
            if let data, !data.isEmpty {
                GraphSurface(scene: scene, data: data, kindColors: kindColors(data), selected: scenePosition(selected),
                             viewport: $viewport, size: $stageSize, reduceMotion: reduceMotion,
                             onSelect: { selected = $0.map { scene.nodes[$0].id } },
                             onFocus: { rebuild(focus: scene.nodes[$0].id) })
                    .opacity(isBuilding ? 0.35 : 1)
                    .accessibilityRepresentation { nodeList(data) }
                if isBuilding { ProgressView().controlSize(.large) }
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

    private func kindColors(_ data: GraphData) -> [Color] { data.kinds.map { GraphStyle.color(forKind: $0.name) } }
    private func scenePosition(_ index: Int?) -> Int? { index.flatMap(scene.position(of:)) }

    // MARK: Filters

    private func filterBar(_ data: GraphData) -> some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if focused != nil {
                        Button { selected = nil; rebuild(focus: nil) } label: { Chip("Overview", symbol: "chevron.backward") }
                            .accessibilityIdentifier("graph-overview")
                    }
                    ForEach(data.kinds) { kind in
                        let on = kinds.contains(kind.id)
                        Button { toggle(kind.id) } label: {
                            Chip("\(kind.name) \(kind.count.formatted())", dot: GraphStyle.color(forKind: kind.name), isSelected: on)
                        }
                        .frame(minHeight: 44)
                        .accessibilityLabel("\(kind.name), \(kind.count) nodes")
                        .accessibilityValue(on ? "shown" : "hidden")
                        .accessibilityHint("Shows or hides this kind")
                    }
                }
                .padding(.horizontal, 12)
            }
            .background(palette.page.opacity(0.94))
            Divider()
        }
    }

    private func toggle(_ kind: Int) {
        var next = kinds
        if next.contains(kind) { next.remove(kind) } else { next.insert(kind) }
        guard !next.isEmpty else { return }
        kinds = next
        // A kind switched off takes its page out of the selection too.
        if let selected, let data, !next.contains(data.nodes[selected].kind) { self.selected = nil }
        rebuild(focus: focused)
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

    /// Selects a node and brings it to the middle. A node outside the current scene opens
    /// its neighbourhood, which is the scene it is in.
    private func reveal(_ index: Int) {
        isSearching = false
        query = ""
        guard let data else { return }
        selected = index
        if !kinds.contains(data.nodes[index].kind) { kinds.insert(data.nodes[index].kind) }
        if let position = scene.position(of: index) {
            let node = scene.nodes[position]
            let target = viewport.centered(x: node.x, y: node.y, scale: max(viewport.scale, 2), in: stageSize)
            if reduceMotion { viewport = target } else { withAnimation(.snappy(duration: 0.4)) { viewport = target } }
        } else {
            rebuild(focus: index)
        }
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
        Button { rebuild(focus: index) } label: {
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
            if scene.isPartial {
                Text(focused == nil
                     ? "Showing the \(scene.nodes.count) best-connected. Search or double tap a node to see its neighbourhood."
                     : "Showing the closest \(scene.nodes.count). Open a neighbour to move on.")
                    .font(Typo.ui(13)).foregroundStyle(palette.tertiary)
            }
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
    private func nodeList(_ data: GraphData) -> some View {
        List {
            ForEach(scene.nodes.indices.sorted { scene.nodes[$0].degree > scene.nodes[$1].degree }.prefix(60), id: \.self) { position in
                let index = scene.nodes[position].id
                Button { selected = index } label: {
                    Text("\(data.nodes[index].title), \(data.kinds[data.nodes[index].kind].name), \(data.nodes[index].degree) links")
                }
                .accessibilityAddTraits(selected == index ? .isSelected : [])
            }
        }
    }
}

/// The map with its gestures: pinch to zoom, drag to pan, tap a node to select it, double
/// tap to open its neighbourhood, tap empty space to clear.
struct GraphSurface: View {
    let scene: GraphScene
    let data: GraphData
    let kindColors: [Color]
    let selected: Int?
    @Binding var viewport: GraphViewport
    /// Reported to the screen, which needs it to centre on a node.
    @Binding var size: CGSize
    let reduceMotion: Bool
    let onSelect: (Int?) -> Void
    let onFocus: (Int) -> Void

    @Environment(\.palette) private var palette
    @State private var pinchStart: GraphViewport?
    @State private var dragStart: GraphViewport?

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            GraphCanvas(scene: scene, data: data, kindColors: kindColors, palette: palette, selected: selected, viewport: viewport)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 6)
                        .onChanged { value in
                            let start = dragStart ?? viewport
                            dragStart = start
                            viewport = GraphViewport(scale: start.scale, panX: start.panX + value.translation.width, panY: start.panY + value.translation.height)
                        }
                        .onEnded { _ in dragStart = nil }
                )
                .simultaneousGesture(
                    MagnifyGesture()
                        .onChanged { value in
                            let start = pinchStart ?? viewport
                            pinchStart = start
                            let anchor = CGPoint(x: value.startAnchor.x * size.width, y: value.startAnchor.y * size.height)
                            viewport = viewport.zoomed(from: start, factor: value.magnification, anchor: anchor, in: size)
                        }
                        .onEnded { _ in pinchStart = nil }
                )
                .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { tap in
                    if let hit = node(near: tap.location, in: size) { onSelect(hit); onFocus(hit) }
                })
                .simultaneousGesture(SpatialTapGesture(count: 1).onEnded { tap in
                    onSelect(node(near: tap.location, in: size))
                })
                .onAppear { self.size = size }
                .onChange(of: size) { _, new in self.size = new }
        }
    }

    /// The nearest node within a fingertip (at least 22 points), or nil for empty space.
    private func node(near point: CGPoint, in size: CGSize) -> Int? {
        var best: (position: Int, distance: CGFloat)?
        for (position, node) in scene.nodes.enumerated() {
            let p = viewport.point(x: node.x, y: node.y, in: size)
            let reach = max(22, GraphStyle.radius(degree: node.degree) + 8)
            let distance = hypot(p.x - point.x, p.y - point.y)
            if distance <= reach, distance < (best?.distance ?? .infinity) { best = (position, distance) }
        }
        return best?.position
    }
}
