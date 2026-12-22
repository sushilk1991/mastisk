import CoreaderKit
import CoreaderUI
import SwiftUI

/// The window outside a book: the iPad app's sidebar beside the section it selects. Every
/// section starts with a `PageBar` and draws its groups as `CardSection`s.
struct Shell: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette

    static let barHeight: CGFloat = 52
    /// The one left and right edge every section keeps to.
    static let margin: CGFloat = 32

    var body: some View {
        HStack(spacing: 0) {
            if app.showsSidebar {
                Sidebar()
                    .frame(width: 216)
                    .transition(.move(edge: .leading))
                Hairline(vertical: true)
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.page)
        }
        .task(id: app.section.needsMastisk) {
            // Once for the sidebar's status line, then slowly while a Mastisk section is on screen.
            repeat {
                // In a task of its own: changing section must not cut a sync short.
                await Task { await app.hub.refresh(libraryRoot: app.library.root) }.value
                try? await Task.sleep(for: .seconds(60))
            } while !Task.isCancelled && app.section.needsMastisk
        }
    }

    @ViewBuilder private var content: some View {
        switch app.section {
        case .library: ShelfView()
        case .notebook: NotebookView()
        case .graph: GraphView()
        case .review: ReviewView()
        case .settings: SettingsView()
        default: HubView(section: app.section)
        }
    }
}

extension AppSection {
    /// Sections that show what Mastisk holds; the others work from this Mac's library alone.
    var needsMastisk: Bool { ![.library, .notebook, .graph, .review, .settings].contains(self) }

    /// ⌘1 to ⌘9: the first nine sections, in sidebar order.
    static let numbered = Array(macGroups.flatMap(\.sections).prefix(9))
    var shortcutNumber: Int? { Self.numbered.firstIndex(of: self).map { $0 + 1 } }
}

// MARK: - Sidebar

private struct Sidebar: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 0) {
            // The window's own buttons and the toggle share the bar's centre line; the name
            // below starts where the headings do.
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                SidebarToggle()
            }
            .padding(.trailing, 10)
            .frame(height: Shell.barHeight)

            HStack(spacing: 8) {
                Text("Coreader")
                    .font(Typo.display(19, weight: .semibold)).italic()
                    .foregroundStyle(palette.ink)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                TestDataTag()
            }
            .padding(.leading, 20).padding(.trailing, 14)
            .padding(.bottom, 10)

            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(AppSection.macGroups) { group in
                        Text(group.title)
                            .font(Typo.ui(12, weight: .semibold))
                            .foregroundStyle(palette.secondary)
                            .padding(.leading, 10)
                            .padding(.top, group.id == AppSection.macGroups.first?.id ? 4 : 14)
                            .padding(.bottom, 3)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(group.sections) { SidebarRow(section: $0) }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 16)
            }
            .scrollContentBackground(.hidden)

            SyncFooter()
        }
        .background(palette.surface)
    }
}

private struct SidebarRow: View {
    let section: AppSection
    @Environment(AppModel.self) private var app

    var body: some View {
        let badge = section == .review ? app.review.due.count : 0
        SidebarLabel(title: section.title, symbol: section.symbol, badge: badge, isOn: app.section == section) { app.go(section) }
            .help(section.shortcutNumber.map { "\(section.title) (⌘\($0))" } ?? section.title)
            .accessibilityValue(badge > 0 ? "\(badge) due" : "")
    }
}

/// One row of a list of places: the sidebar's, and the Find Books sheet's.
struct SidebarLabel: View {
    let title: String
    let symbol: String
    var badge = 0
    let isOn: Bool
    let action: () -> Void
    @Environment(\.palette) private var palette
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isOn ? Color.white : palette.accent)
                    .frame(width: 20)
                Text(title)
                    .font(Typo.ui(13, weight: isOn ? .semibold : .regular))
                    .foregroundStyle(isOn ? Color.white : palette.ink)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if badge > 0 {
                    Text("\(badge)")
                        .font(Typo.ui(12, weight: .medium).monospacedDigit())
                        .foregroundStyle(isOn ? Color.white : palette.secondary)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(isOn ? palette.accentFill : (hovering ? palette.ink.opacity(0.06) : .clear), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct SidebarToggle: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        ChromeButton(symbol: "sidebar.leading", help: app.showsSidebar ? "Hide sidebar (⌃⌘S)" : "Show sidebar (⌃⌘S)") {
            withAnimation(.easeInOut(duration: 0.2)) { app.showsSidebar.toggle() }
        }
    }
}

/// Where Mastisk stands: connected or not, what is waiting to be sent, and Sync Now. What is
/// waiting or was refused opens above it, to retry or discard.
private struct SyncFooter: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var showsQueue = false

    private var hub: HubModel { app.hub }

    var body: some View {
        let waiting = hub.status?.pendingCount ?? 0, failed = hub.status?.failedCount ?? 0
        HStack(spacing: 8) {
            Circle().fill(dotColor).frame(width: 7, height: 7).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(connection).font(Typo.ui(12, weight: .medium)).foregroundStyle(palette.ink).lineLimit(1)
                if waiting + failed > 0 {
                    Button { showsQueue = true } label: {
                        Text([waiting > 0 ? "\(waiting) waiting" : nil, failed > 0 ? "\(failed) failed" : nil].compactMap { $0 }.joined(separator: " · "))
                            .font(Typo.ui(11, weight: .medium).monospacedDigit())
                            .foregroundStyle(failed > 0 ? palette.danger : palette.accent)
                    }
                    .buttonStyle(.plain)
                    .help("Show what has not reached Mastisk, to retry or discard")
                } else if let mirror = app.mirror, mirror.phase == .offline {
                    Text(mirror.statusLine).font(Typo.ui(11)).foregroundStyle(palette.secondary).lineLimit(2)
                } else if let last = hub.lastSynced {
                    HStack(spacing: 3) { Text(hub.isOffline ? "Last synced" : "Synced"); AgoText(date: last) }
                        .font(Typo.ui(11)).foregroundStyle(palette.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if hub.isSyncing {
                ProgressView().controlSize(.small).frame(width: 30, height: 30)
            } else {
                ChromeButton(symbol: "arrow.triangle.2.circlepath", help: "Sync now (⌘R)") {
                    Task { await hub.refresh(libraryRoot: app.library.root) }
                }
            }
        }
        .padding(.leading, 20).padding(.trailing, 10)
        .frame(height: 50)
        .overlay(alignment: .top) { Hairline() }
        .popover(isPresented: $showsQueue, arrowEdge: .trailing) {
            ScrollView { FailedList() }
                .scrollBounceBehavior(.basedOnSize)
                .environment(app).environment(\.palette, palette)
                .frame(width: 420).frame(maxHeight: 460).fixedSize(horizontal: false, vertical: true)
                .background(palette.raised)
        }
        .onChange(of: waiting + failed == 0) { _, none in if none { showsQueue = false } }
    }

    private var dotColor: Color {
        if hub.isConnected { return palette.positive }
        return hub.isOffline || (hub.baseURL == nil && hub.hasLooked) ? palette.danger : palette.tertiary
    }

    private var connection: String {
        if hub.baseURL == nil { return hub.hasLooked ? "No Mastisk found" : "Looking for Mastisk…" }
        if hub.isConnected { return "Mastisk on \(hub.hostName ?? "your network")" }
        return hub.isOffline ? "Mastisk offline" : "Connecting…"
    }
}

// MARK: - Pages

/// The top of every section: its name, then what can be done here. It also holds the sidebar
/// button, and leaves room for the window buttons, while the sidebar is hidden.
struct PageBar<Actions: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder var actions: Actions
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 8) {
            if !app.showsSidebar { SidebarToggle().padding(.leading, 64) }
            Text(title).font(Typo.ui(15, weight: .semibold)).foregroundStyle(palette.ink).lineLimit(1)
                .fixedSize()
                .accessibilityAddTraits(.isHeader)
            if !app.showsSidebar { TestDataTag() }
            if let detail { Text(detail).font(Typo.ui(12.5).monospacedDigit()).foregroundStyle(palette.secondary).lineLimit(1) }
            Spacer(minLength: 12)
            actions
        }
        .padding(.leading, app.showsSidebar ? Shell.margin : 24)
        .padding(.trailing, Shell.margin)
        .frame(height: Shell.barHeight)
        .background(palette.page)
        .overlay(alignment: .bottom) { Hairline() }
    }
}

extension PageBar where Actions == EmptyView {
    init(title: String, detail: String? = nil) { self.init(title: title, detail: detail) { EmptyView() } }
}

/// A scrolling page: one column of cards, centred, no wider than reads well.
struct Page<Content: View>: View {
    var width: CGFloat = 760
    /// A conversation grows downward: stay at the newest end.
    var followsEnd = false
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            content
                .frame(maxWidth: width, alignment: .leading)
                .padding(.horizontal, Shell.margin)
                .padding(.top, 24)
                .padding(.bottom, 48)
                .frame(maxWidth: .infinity)
        }
        .scrollContentBackground(.hidden)
        .defaultScrollAnchor(followsEnd ? .bottom : .top)
    }
}

/// A group of rows on one raised card under a plain heading: the iPad's inset grouped section.
struct CardSection<Content: View>: View {
    var title: String?
    var detail: String?
    @ViewBuilder var content: Content
    @Environment(\.palette) private var palette

    init(_ title: String? = nil, detail: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.detail = detail
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).groupHeading(palette)
                    Spacer(minLength: 8)
                    if let detail { Text(detail).font(Typo.ui(12).monospacedDigit()).foregroundStyle(palette.tertiary) }
                }
                .padding(.horizontal, 16)
            }
            VStack(spacing: 0) {
                Group(subviews: content) { rows in
                    ForEach(rows) { row in
                        row
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16).padding(.vertical, 11)
                        if row.id != rows.last?.id {
                            Hairline().padding(.leading, 16)
                        }
                    }
                }
            }
            .raisedCard(palette)
        }
    }
}

/// The thinnest line the display can draw. A fixed half point falls between pixels, and
/// disappears, on a display that is not Retina.
struct Hairline: View {
    var vertical = false
    @Environment(\.palette) private var palette
    @Environment(\.pixelLength) private var pixel

    var body: some View {
        Rectangle().fill(palette.rule).frame(width: vertical ? pixel : nil, height: vertical ? nil : pixel).accessibilityHidden(true)
    }
}

extension View {
    /// The heading over a group of rows, as on the iPad.
    func groupHeading(_ palette: Palette) -> some View {
        font(Typo.ui(13, weight: .semibold)).foregroundStyle(palette.secondary).accessibilityAddTraits(.isHeader)
    }

    /// The card every group, field and panel sits on.
    func raisedCard(_ palette: Palette) -> some View {
        background(palette.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(palette.rule.opacity(0.7), lineWidth: 0.5))
    }
}

/// The main action of a bar or a card: a filled capsule.
struct CapsuleButton: View {
    let title: String
    var symbol: String?
    let action: () -> Void
    @Environment(\.palette) private var palette
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).font(.system(size: 11, weight: .semibold)) }
                Text(title).font(Typo.ui(13, weight: .semibold))
            }
            .foregroundStyle(isEnabled ? Color.white : palette.tertiary)
            .padding(.horizontal, 14).frame(height: 28)
            .background(isEnabled ? palette.accentFill : palette.ink.opacity(0.07), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// A search field in a capsule, for a page bar or a list.
struct SearchCapsule: View {
    let prompt: String
    @Binding var text: String
    var focus: FocusState<Bool>.Binding
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium)).foregroundStyle(palette.tertiary).accessibilityHidden(true)
            TextField("", text: $text, prompt: Text(prompt).foregroundStyle(palette.tertiary))
                .textFieldStyle(.plain).font(Typo.ui(13)).foregroundStyle(palette.ink)
                .focused(focus)
                .accessibilityLabel(prompt)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(palette.tertiary) }
                    .buttonStyle(.plain).accessibilityLabel("Clear search").help("Clear search")
            }
        }
        .padding(.horizontal, 10).frame(height: 28)
        .background(palette.raised, in: Capsule())
        .overlay(Capsule().strokeBorder(focus.wrappedValue ? palette.accent.opacity(0.6) : palette.rule, lineWidth: focus.wrappedValue ? 1 : 0.5))
    }
}
