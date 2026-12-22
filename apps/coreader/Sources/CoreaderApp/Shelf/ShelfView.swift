import CoreaderKit
import CoreaderUI
import SwiftUI
import UniformTypeIdentifiers

struct ShelfView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var width: CGFloat = 0
    @State private var isDropTarget = false
    @FocusState private var searchFocused: Bool

    /// As many equal columns as fit, stretched to fill the width: the last one ends on the same
    /// edge as the cards and buttons above it.
    private static let gap: CGFloat = 28
    private var columnCount: Int { max(2, Int((width + Self.gap) / (156 + Self.gap))) }
    private var cellWidth: CGFloat { max(100, ((width - Self.gap * CGFloat(columnCount - 1)) / CGFloat(columnCount)).rounded(.down)) }
    /// Covers are whole points wide; the points left over go between them, so the last one ends on the page's edge.
    private var columnGap: CGFloat { max(Self.gap, (width - cellWidth * CGFloat(columnCount)) / CGFloat(columnCount - 1)) }

    var body: some View {
        @Bindable var shelf = app.shelf
        let visible = shelf.visible(app.books)
        VStack(spacing: 0) {
            header
            if app.isFirstSync {
                VStack(spacing: 12) {
                    ProgressView().controlSize(.small)
                    Text("Syncing with \(app.mirror?.host ?? "Mastisk")…").font(Typo.ui(13)).foregroundStyle(palette.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if app.books.isEmpty, app.isLoaded, let mirror = app.mirror, mirror.lastSynced == nil, mirror.phase == .offline {
                // Nothing has ever arrived: not an empty library to fill, a server not reached yet.
                VStack(spacing: 8) {
                    Text("Can\u{2019}t reach \(mirror.host).").font(Typo.display(24, weight: .regular)).foregroundStyle(palette.ink)
                    Text("Your library appears after the first sync.").font(Typo.ui(13)).foregroundStyle(palette.secondary)
                    Button("Try again") { Task { await mirror.syncNow() } }.padding(.top, 6)
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if app.books.isEmpty && app.isLoaded {
                EmptyShelf(isDropTarget: isDropTarget)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        controls
                            .padding(.bottom, 20)
                        if shelf.tab == .library, !shelf.hasFilters {
                            Today(isWide: width >= 760)
                                .padding(.bottom, 28)
                        }
                        if visible.isEmpty {
                            NoMatches(shelf: shelf)
                        } else {
                            LazyVGrid(columns: Array(repeating: GridItem(.fixed(cellWidth), spacing: columnGap, alignment: .topLeading), count: columnCount),
                                      alignment: .leading, spacing: 32) {
                                ForEach(visible) { entry in
                                    BookCell(entry: entry, shelf: shelf, width: cellWidth)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, Shell.margin)
                    .padding(.top, 20)
                    .padding(.bottom, 56)
                }
                .scrollContentBackground(.hidden)
                // The space there is, not what the grid takes: the grid is sized from this.
                .frame(minWidth: 0, maxWidth: .infinity)
                .onGeometryChange(for: CGFloat.self) { $0.size.width - Shell.margin * 2 } action: { width = $0 }
            }
        }
        // The sidebar says this while it is showing.
        .overlay(alignment: .bottom) { if !app.showsSidebar, let mirror = app.mirror { SyncStatusLine(mirror: mirror) } }
        .overlay {
            if isDropTarget && !app.books.isEmpty {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(palette.accent, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                    .background(palette.accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding(14)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTarget) { providers in
            Task {
                var urls: [URL] = []
                for provider in providers {
                    if let url = try? await provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier) as? Data,
                       let file = URL(dataRepresentation: url, relativeTo: nil) { urls.append(file) }
                }
                app.importer.importFiles(urls)
            }
            return true
        }
        .sheet(item: $shelf.detail) { entry in
            BookDetail(entryID: entry.id)
                .environment(app)
                .environment(\.palette, palette)
        }
    }

    // MARK: Header

    private var header: some View {
        @Bindable var shelf = app.shelf
        return PageBar(title: AppSection.library.title) {
            SearchCapsule(prompt: "Search library", text: $shelf.query, focus: $searchFocused).frame(width: 200)
            Menu {
                Button("Add Files…") { app.importer.chooseFiles() }
                Button("Add from Link…") { app.overlay = .addLink }
                Button("Find Books on Your Macs and iCloud…") { app.overlay = .findBooks }
                Button("Import from Apple Books…") { app.overlay = .appleBooks }
            } label: {
                Label("Add", systemImage: "plus")
                    .font(Typo.ui(13, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 14).frame(height: 28)
                    .background(palette.accentFill, in: Capsule())
            } primaryAction: {
                app.importer.chooseFiles()
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("Add books (click) or add from a link (hold)")
        }
        // The window gives its first field the focus; a shelf is for looking at first.
        .onAppear { DispatchQueue.main.async { searchFocused = false } }
        .background {
            Button("") { searchFocused = true }.keyboardShortcut("f", modifiers: .command).opacity(0)
        }
    }

    // MARK: Which books

    private var controls: some View {
        @Bindable var shelf = app.shelf
        return HStack(spacing: 10) {
            Picker("Shelf", selection: $shelf.tab) {
                ForEach(ShelfTab.allCases) { tab in
                    let count = tab.status.map { s in app.books.filter { $0.book.status == s }.count } ?? app.books.count
                    Text(count > 0 ? "\(tab.title)  \(count)" : tab.title).tag(tab)
                }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()

            Spacer(minLength: 12)

            if let kind = shelf.kind {
                ActiveFilter(title: kind.shelfTitle) { shelf.kind = nil }
            }
            if let stars = shelf.stars {
                ActiveFilter(title: "\(stars) \(stars == 1 ? "star" : "stars")") { shelf.stars = nil }
            }

            Menu {
                Section("Show") {
                    Picker("Show", selection: $shelf.kind) {
                        Text("All").tag(BookKind?.none)
                        Text("Books").tag(BookKind?.some(.book))
                        Text("Papers").tag(BookKind?.some(.paper))
                        Text("Articles").tag(BookKind?.some(.article))
                    }
                    .pickerStyle(.inline).labelsHidden()
                }
                Section("Rating") {
                    Picker("Rating", selection: $shelf.stars) {
                        Text("Any rating").tag(Int?.none)
                        ForEach(1...5, id: \.self) { Text(String(repeating: "\u{2605}", count: $0)).tag(Int?.some($0)) }
                    }
                    .pickerStyle(.inline).labelsHidden()
                }
                Section("Sort by") {
                    Picker("Sort by", selection: $shelf.sort) {
                        ForEach(ShelfSort.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.inline).labelsHidden()
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "line.3.horizontal.decrease").font(.system(size: 11, weight: .medium))
                    Text("Filter & Sort").font(Typo.ui(12.5))
                }
                .foregroundStyle(palette.ink)
                .padding(.horizontal, 12)
                .frame(height: 26)
                .background(palette.raised, in: Capsule())
                .overlay(Capsule().strokeBorder(palette.rule, lineWidth: 0.5))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Filter by type or rating, and choose the order")
        }
    }
}

/// A filter that is on, shown beside the menu so it is never a hidden state; the x clears it.
struct ActiveFilter: View {
    let title: String
    var swatch: Color?
    let clear: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: clear) {
            HStack(spacing: 5) {
                if let swatch { Circle().fill(swatch).frame(width: 8, height: 8) }
                Text(title).font(Typo.ui(12, weight: .medium))
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
            }
            .foregroundStyle(palette.accent)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(palette.accent.opacity(0.14), in: Capsule())
        }
        .buttonStyle(.plain)
        .help("Remove this filter")
        .accessibilityLabel("Filter: \(title). Remove")
    }
}

private extension BookKind {
    var shelfTitle: String {
        switch self {
        case .book: "Books"
        case .paper: "Papers"
        case .article: "Articles"
        }
    }
}

// MARK: - Pieces

struct ChromeButton: View {
    let symbol: String
    let help: String
    var badge = 0
    var badgeNoun = ""
    var isOn = false
    let action: () -> Void
    @Environment(\.palette) private var palette
    @State private var hovering = false

    /// The help text without its shortcut: VoiceOver reads the shortcut from the menu.
    private var name: String {
        help.range(of: " (", options: .backwards).map { String(help[..<$0.lowerBound]) } ?? help
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(isOn ? palette.accent : (hovering ? palette.ink : palette.secondary))
                .frame(width: 30, height: 30)
                .background(isOn ? palette.accent.opacity(0.12) : (hovering ? palette.ink.opacity(0.06) : .clear),
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    if badge > 0 {
                        Text("\(badge)")
                            .font(.system(size: 9, weight: .bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .frame(minWidth: 14, minHeight: 14)
                            .background(palette.accent, in: Capsule())
                            .offset(x: 3, y: -2)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(name)
        .accessibilityValue(badge > 0 ? "\(badge) \(badgeNoun)" : "")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

struct FilterChip: View {
    let title: String
    let isOn: Bool
    let action: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Typo.ui(12, weight: isOn ? .semibold : .regular))
                .foregroundStyle(isOn ? palette.ink : palette.secondary)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(isOn ? palette.ink.opacity(0.08) : .clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// One book on the shelf.
private struct BookCell: View {
    let entry: BookEntry
    let shelf: ShelfModel
    /// Every cell in the grid is this wide, whatever the shape of its cover.
    let width: CGFloat
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var hovering = false

    // Kept deliberately flat. The grid builds a whole row of these in one frame while
    // scrolling, so every control here is paid for six or more times at once: buttons,
    // five-icon ratings, tooltips and menu buttons per cell were what made the shelf
    // stutter. The menu button exists only under the pointer.
    var body: some View {
        let book = entry.book
        VStack(alignment: .leading, spacing: 0) {
            Button { app.open(entry.id) } label: {
                BookCover(entry: entry, width: width)
                    .overlay(alignment: .topTrailing) {
                        if book.status == .read {
                            Image(systemName: "checkmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 18, height: 18)
                                .background(Color(hex: 0x4E7A52), in: Circle())
                                .overlay(Circle().strokeBorder(.white.opacity(0.7), lineWidth: 1))
                                .offset(x: 6, y: -6)
                                .accessibilityLabel("Read")
                        }
                    }
                    .offset(y: hovering ? -4 : 0)
                    .animation(.spring(duration: 0.3), value: hovering)
            }
            .buttonStyle(.plain)
            .padding(.bottom, 12)

            Button { shelf.detail = entry } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(book.title)
                        .font(Typo.display(13.5, weight: .medium))
                        .foregroundStyle(palette.ink)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if !book.authorLine.isEmpty {
                        Text(book.shortAuthors)
                            .font(Typo.ui(11.5))
                            .foregroundStyle(palette.secondary)
                            .lineLimit(1)
                    }
                }
                // Room for two lines of title and one of authors, so the line under it is level across a row.
                .frame(maxWidth: .infinity, minHeight: 52, alignment: .topLeading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Details")

            HStack(spacing: 6) {
                if let status = app.busyBooks[entry.id] {
                    ProgressView().controlSize(.mini)
                    Text(status).font(Typo.ui(10.5)).foregroundStyle(palette.tertiary).lineLimit(1)
                } else {
                    // A rated book always shows its stars; an unrated one shows none until the pointer
                    // arrives (the context menu rates too), so a shelf of unrated books is not a wall of empty stars.
                    // The five star buttons are half the cost of building a cell, so until
                    // the pointer arrives the rating is a picture. A click that somehow
                    // lands on the picture brings the buttons in.
                    if hovering {
                        StarRating(rating: book.rating, size: 10) { app.setRating($0, for: entry.id) }
                    } else if let rating = book.rating {
                        Button { hovering = true } label: { StarPicture(rating: rating, size: 10) }
                            .buttonStyle(.plain)
                            .accessibilityRepresentation { StarRating(rating: book.rating, size: 10) { app.setRating($0, for: entry.id) } }
                    } else {
                        Text(ProgressText.line(for: book)).font(Typo.ui(11).monospacedDigit()).foregroundStyle(palette.tertiary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                Text(book.format == .article ? "WEB" : book.format.rawValue.uppercased())
                    .font(.system(size: 8.5, weight: .semibold))
                    .tracking(0.5)
                    .foregroundStyle(palette.tertiary)
                let dots = Image(systemName: "ellipsis")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.secondary)
                    .frame(width: 18, height: 16)
                    .contentShape(Rectangle())
                if hovering {
                    Menu { BookMenu(entry: entry, shelf: shelf) } label: { dots }
                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                        .accessibilityLabel("Actions for \(book.title)")
                } else {
                    dots.accessibilityHidden(true)
                }
            }
            .frame(height: 16)
            .padding(.top, 6)
        }
        .frame(width: width, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu { BookMenu(entry: entry, shelf: shelf) }
    }
}

struct BookMenu: View {
    let entry: BookEntry
    var shelf: ShelfModel?
    @Environment(AppModel.self) private var app

    var body: some View {
        Button("Open") { app.open(entry.id) }
        if let shelf { Button("Details…") { shelf.detail = entry } }
        Divider()
        Picker("Shelf", selection: Binding(get: { entry.book.status }, set: { app.setStatus($0, for: entry.id) })) {
            ForEach(ReadingStatus.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        Picker("Rating", selection: Binding(get: { entry.book.rating ?? 0 }, set: { app.setRating($0 == 0 ? nil : $0, for: entry.id) })) {
            Text("None").tag(0)
            ForEach(1...5, id: \.self) { Text(String(repeating: "★", count: $0)).tag($0) }
        }
        Picker("Kind", selection: Binding(get: { entry.book.kind }, set: { kind in app.update(entry.id) { $0.kind = kind } })) {
            Text("Book").tag(BookKind.book)
            Text("Paper").tag(BookKind.paper)
            Text("Article").tag(BookKind.article)
        }
        Divider()
        Button("Design a New Cover") { Task { await app.importer.redesignCover(for: entry.id) } }
        Button("Show Notes in Finder") { app.revealInFinder(entry.id) }
        Divider()
        Button("Remove from Library…", role: .destructive) { app.confirmDelete = entry }
    }
}

/// Top of the library: what to pick up next, and today's reading at a glance. Two cards of one
/// height; a narrow window stacks them.
private struct Today: View {
    let isWide: Bool
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette

    private var current: [BookEntry] {
        app.books.filter { $0.book.status == .reading }
            .sorted { ($0.book.lastOpenedAt ?? .distantPast) > ($1.book.lastOpenedAt ?? .distantPast) }
    }

    var body: some View {
        let layout = isWide ? AnyLayout(HStackLayout(alignment: .top, spacing: 20)) : AnyLayout(VStackLayout(spacing: 16))
        layout {
            Group {
                if let lead = current.first { resume(lead) } else { nothing }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .raisedCard(palette)
            TodayStats()
                .padding(16)
                .frame(maxWidth: isWide ? 320 : .infinity, maxHeight: .infinity, alignment: .topLeading)
                .raisedCard(palette)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var nothing: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Nothing on the go").font(Typo.display(20, weight: .semibold)).foregroundStyle(palette.ink)
            Text("Pick a book to start.").font(Typo.ui(13.5)).foregroundStyle(palette.secondary)
        }
    }

    private func resume(_ lead: BookEntry) -> some View {
        HStack(alignment: .center, spacing: 18) {
            // Keyed by book: every cover file is called cover.jpg, so without this the picture of the
            // book that was shown first stays when the lead changes.
            Button { app.open(lead.id) } label: { BookCover(entry: lead, width: 80).id(lead.id) }
                .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 0) {
                Text("Continue reading").font(Typo.ui(12, weight: .semibold)).foregroundStyle(palette.secondary)
                Text(lead.book.title)
                    .font(Typo.display(19, weight: .semibold))
                    .foregroundStyle(palette.ink)
                    .lineLimit(2)
                    .padding(.top, 4)
                if !lead.book.authorLine.isEmpty {
                    Text(lead.book.shortAuthors).font(Typo.ui(12.5)).foregroundStyle(palette.secondary).lineLimit(1).padding(.top, 2)
                }
                HStack(spacing: 10) {
                    ProgressLine(value: lead.book.progress).frame(maxWidth: 180)
                    Text(progressText(lead.book)).font(Typo.ui(12).monospacedDigit()).foregroundStyle(palette.secondary).lineLimit(1).fixedSize()
                }
                .padding(.top, 10)
                CapsuleButton(title: "Resume") { app.open(lead.id) }
                    .keyboardShortcut(.defaultAction)
                    .padding(.top, 12)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if isWide, current.count > 1 {
                HStack(alignment: .bottom, spacing: 10) {
                    ForEach(current.dropFirst().prefix(3)) { other in
                        Button { app.open(other.id) } label: { BookCover(entry: other, width: 52) }
                            .buttonStyle(.plain)
                            .help(other.book.title)
                    }
                }
            }
        }
    }

    private func progressText(_ book: Book) -> String {
        let percent = "\(book.progress.percent)%"
        guard book.secondsRead > 300, book.progress > 0.03, book.progress < 0.99 else { return percent }
        let remaining = book.secondsRead / book.progress * (1 - book.progress)
        return "\(percent)  ·  about \(Duration.seconds(remaining).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated, maximumUnitCount: 1))) left"
    }
}

/// Today's reading: minutes, streak, notes, the week, and the review waiting.
private struct TodayStats: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette

    var body: some View {
        let review = app.review
        VStack(alignment: .leading, spacing: 12) {
            StatTiles([
                ("\(review.secondsToday.minutes)", "min today"),
                ("\(review.streak)", "day streak"),
                ("\(review.all.filter { $0.annotation.kind != .image }.count)", "notes"),
            ])
            // An empty week is a row of letters under nothing: left out until there is something to show.
            if review.week.contains(where: { $0.seconds >= 60 }) {
                SeriesChart(review.week.map { SeriesChart.Point(date: $0.day, value: $0.seconds / 60) },
                            unit: "minutes", height: 44, showsValueAxis: false)
            }
            Spacer(minLength: 0)
            LinkRow(title: review.due.isEmpty ? "Review is clear for today" : "\(review.due.count) highlight\(review.due.count == 1 ? "" : "s") to review") { app.go(.review) }
        }
    }
}

struct ProgressLine: View {
    let value: Double
    @Environment(\.palette) private var palette

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(palette.rule)
                Capsule().fill(palette.ink.opacity(0.75)).frame(width: max(3, geo.size.width * min(max(value, 0), 1)))
            }
        }
        .frame(height: 3)
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue("\(value.percent) percent")
    }
}

private struct EmptyShelf: View {
    let isDropTarget: Bool
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            HStack(spacing: -34) {
                ForEach(Array(["The Art of\nDoing Science", "Notes on\nReading", "Attention Is\nAll You Need"].enumerated()), id: \.offset) { i, title in
                    PlaceholderCover(book: Book(title: title, authors: [], format: .epub, fileName: ""))
                        .frame(width: 104, height: 156)
                        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                        .shadow(color: .black.opacity(0.2), radius: 10, y: 6)
                        .rotationEffect(.degrees(Double(i - 1) * 7))
                        .offset(y: i == 1 ? -10 : 4)
                        .zIndex(i == 1 ? 1 : 0)
                }
            }
            .padding(.bottom, 36)
            Text("Your shelf is empty")
                .font(Typo.display(30, weight: .regular))
                .foregroundStyle(palette.ink)
            Text("Drop EPUB, PDF, MOBI or AZW3 files here, or find the ones\nalready on your Macs, in iCloud and in Apple Books.")
                .font(Typo.ui(14))
                .foregroundStyle(palette.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .padding(.top, 8)
            HStack(spacing: 10) {
                Button { app.importer.chooseFiles() } label: {
                    Text("Add Books…")
                        .font(Typo.ui(13, weight: .semibold))
                        .foregroundStyle(palette.page)
                        .padding(.horizontal, 20).frame(height: 36)
                        .background(palette.accentFill, in: Capsule())
                }
                .buttonStyle(.plain)
                Button { app.overlay = .findBooks } label: {
                    Text("Find Books…")
                        .font(Typo.ui(13, weight: .medium))
                        .foregroundStyle(palette.ink)
                        .padding(.horizontal, 20).frame(height: 36)
                        .overlay(Capsule().strokeBorder(palette.rule, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 26)
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            if isDropTarget {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(palette.accent, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                    .padding(18)
            }
        }
    }
}

private struct NoMatches: View {
    let shelf: ShelfModel
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 10) {
            Text(shelf.hasFilters ? "Nothing matches these filters" : "Nothing on this shelf yet")
                .font(Typo.display(20, weight: .regular))
                .foregroundStyle(palette.ink)
            if shelf.hasFilters {
                Button("Clear filters") { shelf.clearFilters() }
                    .buttonStyle(.plain)
                    .font(Typo.ui(13, weight: .medium))
                    .foregroundStyle(palette.accent)
            } else {
                Text("Books move here as you mark them.")
                    .font(Typo.ui(13))
                    .foregroundStyle(palette.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 80)
    }
}
