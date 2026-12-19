import CoreaderKit
import CoreaderUI
import SwiftUI
import UniformTypeIdentifiers

struct ShelfView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var shelf = ShelfModel()
    @State private var isDropTarget = false
    @FocusState private var searchFocused: Bool

    private let columns = [GridItem(.adaptive(minimum: 150 * BookCover.growth, maximum: 230), spacing: 30, alignment: .topLeading)]

    var body: some View {
        @Bindable var shelf = shelf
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
                        if shelf.tab == .library, !shelf.hasFilters {
                            Today(shelf: shelf)
                                .padding(.bottom, 28)
                        }
                        filters(count: visible.count)
                            .padding(.bottom, 24)
                        if visible.isEmpty {
                            NoMatches(shelf: shelf)
                        } else {
                            LazyVGrid(columns: columns, alignment: .leading, spacing: 40) {
                                ForEach(visible) { entry in
                                    BookCell(entry: entry, shelf: shelf)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 56)
                    .padding(.top, 28)
                    .padding(.bottom, 64)
                    .frame(maxWidth: 1500, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
                .scrollContentBackground(.hidden)
            }
        }
        .background(palette.surface)
        .overlay(alignment: .bottom) { if let mirror = app.mirror { SyncStatusLine(mirror: mirror) } }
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
        @Bindable var shelf = shelf
        return ZStack {
            // Centred on the window by themselves, so the search field growing does not
            // push them sideways.
            HStack(spacing: 26) {
                ForEach(ShelfTab.allCases) { tab in
                    let count = tab.status.map { s in app.books.filter { $0.book.status == s }.count } ?? app.books.count
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) { shelf.tab = tab }
                    } label: {
                        HStack(spacing: 5) {
                            Text(tab.title)
                                .font(Typo.ui(13, weight: shelf.tab == tab ? .semibold : .regular))
                                .foregroundStyle(shelf.tab == tab ? palette.ink : palette.secondary)
                            if count > 0 {
                                Text("\(count)")
                                    .font(Typo.ui(11).monospacedDigit())
                                    .foregroundStyle(palette.tertiary)
                            }
                        }
                        .padding(.vertical, 6)
                        .overlay(alignment: .bottom) {
                            Rectangle()
                                .fill(shelf.tab == tab ? palette.accent : .clear)
                                .frame(height: 1.5)
                                .offset(y: 4)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(shelf.tab == tab ? .isSelected : [])
                }
            }

            HStack(spacing: 0) {
            Text("Coreader")
                .font(.system(size: 19, weight: .semibold, design: .serif))
                .italic()
                .foregroundStyle(palette.ink)
                .padding(.leading, 84)

            Spacer(minLength: 24)

            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.tertiary)
                        .accessibilityHidden(true)
                    TextField("Search", text: $shelf.query)
                        .accessibilityLabel("Search library")
                        .textFieldStyle(.plain)
                        .font(Typo.ui(13))
                        .foregroundStyle(palette.ink)
                        .focused($searchFocused)
                        .frame(width: searchFocused || !shelf.query.isEmpty ? 170 : 90)
                        .animation(.easeOut(duration: 0.18), value: searchFocused)
                    if !shelf.query.isEmpty {
                        Button { shelf.query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(palette.tertiary) }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Clear search")
                            .help("Clear search")
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(palette.raised.opacity(0.8), in: Capsule())
                .overlay(Capsule().strokeBorder(palette.rule, lineWidth: 0.5))
                .padding(.trailing, 6)

                ChromeButton(symbol: "text.quote", help: "Notebook: all your notes (⇧⌘N)") { app.openNotebook() }
                ChromeButton(symbol: "brain", help: "Mastisk hub: digest, articles, notes and tasks (⇧⌘H)", badge: app.hub.waitingCount, badgeNoun: "waiting to send") { app.openHub() }
                ChromeButton(symbol: "rectangle.stack", help: "Daily review (⇧⌘R)", badge: app.review.due.count, badgeNoun: "due") { app.overlay = .review }
                Menu {
                    Button { app.overlay = .graph } label: { Label("Notes Graph", systemImage: "point.3.connected.trianglepath.dotted") }
                    Button { app.overlay = .settings } label: { Label("Settings…", systemImage: "gearshape") }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(palette.secondary)
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help("More: notes graph, settings")
                .accessibilityLabel("More")

                Menu {
                    Button("Add Files…") { app.importer.chooseFiles() }
                    Button("Add from Link…") { app.overlay = .addLink }
                    Button("Import from Apple Books…") { app.overlay = .appleBooks }
                } label: {
                    Label("Add", systemImage: "plus")
                        .font(Typo.ui(13, weight: .medium))
                        .foregroundStyle(palette.page)
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(palette.ink, in: Capsule())
                } primaryAction: {
                    app.importer.chooseFiles()
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .padding(.leading, 6)
                .help("Add books (click) or add from a link (hold)")
            }
            .padding(.trailing, 20)
            }
        }
        .frame(height: 54)
        .background(palette.surface)
        .overlay(alignment: .bottom) { Rectangle().fill(palette.rule.opacity(0.7)).frame(height: 0.5) }
        .background {
            Button("") { searchFocused = true }.keyboardShortcut("f", modifiers: .command).opacity(0)
        }
    }

    // MARK: Filters

    private func filters(count: Int) -> some View {
        @Bindable var shelf = shelf
        return HStack(spacing: 10) {
            Text(shelf.tab == .library ? "All books" : shelf.tab.title)
                .font(Typo.display(22))
                .foregroundStyle(palette.ink)
            Text("\(count)")
                .font(Typo.ui(13).monospacedDigit())
                .foregroundStyle(palette.tertiary)
                .padding(.top, 5)

            Spacer()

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
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(palette.ink.opacity(0.07), in: Capsule())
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
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var hovering = false
    /// What the cover is drawn at; the text under it keeps to the same edge.
    @State private var coverWidth: CGFloat = 150

    // Kept deliberately flat. The grid builds a whole row of these in one frame while
    // scrolling, so every control here is paid for six or more times at once: buttons,
    // five-icon ratings, tooltips and menu buttons per cell were what made the shelf
    // stutter. The menu button exists only under the pointer.
    var body: some View {
        let book = entry.book
        VStack(alignment: .leading, spacing: 0) {
            Button { app.open(entry.id) } label: {
                BookCover(entry: entry, width: 150, grows: true) { coverWidth = $0 }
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
                    .overlay(alignment: .bottomLeading) {
                        if book.status == .reading, book.progress > 0.005 {
                            Rectangle().fill(.white.opacity(0.95))
                                .frame(width: coverWidth * min(1, book.progress), height: 3)
                                .frame(width: coverWidth, alignment: .leading)
                                .background(.black.opacity(0.35))
                        }
                    }
                    .offset(y: hovering ? -4 : 0)
                    .animation(.spring(duration: 0.3), value: hovering)
            }
            .buttonStyle(.plain)
            .padding(.bottom, 14)

            Button { shelf.detail = entry } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(book.title)
                        .font(Typo.display(13.5, weight: .medium))
                        .foregroundStyle(palette.ink)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if !book.authorLine.isEmpty {
                        Text(book.shortAuthors)
                            .font(Typo.ui(11.5))
                            .foregroundStyle(palette.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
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
        .frame(width: max(150, coverWidth), alignment: .leading)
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

/// Top of the library: what to pick up next, and today's reading at a glance.
private struct Today: View {
    let shelf: ShelfModel
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette

    private var current: [BookEntry] {
        app.books.filter { $0.book.status == .reading }
            .sorted { ($0.book.lastOpenedAt ?? .distantPast) > ($1.book.lastOpenedAt ?? .distantPast) }
    }

    var body: some View {
        if let lead = current.first {
            // One compact row, like Apple Books' Continue: the book to pick up, then today's numbers.
            HStack(alignment: .center, spacing: 20) {
                // Keyed by book: every cover file is called cover.jpg, so without this the picture of the
                // book that was shown first stays when the lead changes.
                Button { app.open(lead.id) } label: { BookCover(entry: lead, width: 64).id(lead.id) }
                    .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 0) {
                    Text("Continue reading").sectionLabel(palette)
                    Text(lead.book.title)
                        .font(Typo.display(21, weight: .regular))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                        .padding(.top, 6)
                    if !lead.book.authorLine.isEmpty {
                        Text(lead.book.shortAuthors)
                            .font(Typo.serif(14, italic: true))
                            .foregroundStyle(palette.secondary)
                            .lineLimit(1)
                            .padding(.top, 2)
                    }
                    HStack(spacing: 10) {
                        ProgressLine(value: lead.book.progress).frame(width: 160)
                        Text(progressText(lead.book))
                            .font(Typo.ui(12).monospacedDigit())
                            .foregroundStyle(palette.secondary)
                            .lineLimit(1)
                    }
                    .padding(.top, 10)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if current.count > 1 {
                    HStack(spacing: 8) {
                        ForEach(current.dropFirst().prefix(3)) { other in
                            Button { app.open(other.id) } label: { BookCover(entry: other, width: 40) }
                                .buttonStyle(.plain)
                                .help(other.book.title)
                        }
                    }
                }

                Button { app.open(lead.id) } label: {
                    Text("Resume")
                        .font(Typo.ui(13, weight: .semibold))
                        .foregroundStyle(palette.page)
                        .padding(.horizontal, 18)
                        .frame(height: 30)
                        .background(palette.accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.defaultAction)

                TodayStats()
                    .frame(width: 230)
            }
            .frame(height: 100)
        } else {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Nothing on the go").sectionLabel(palette)
                    Text("Pick a book to start.")
                        .font(Typo.display(24, weight: .regular))
                        .foregroundStyle(palette.ink)
                }
                Spacer()
                TodayStats().frame(width: 230)
            }
            .frame(height: 100)
        }
    }

    private func progressText(_ book: Book) -> String {
        let percent = "\(book.progress.percent)%"
        guard book.secondsRead > 300, book.progress > 0.03, book.progress < 0.99 else { return percent }
        let remaining = book.secondsRead / book.progress * (1 - book.progress)
        return "\(percent)  ·  about \(Duration.seconds(remaining).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated, maximumUnitCount: 1))) left"
    }
}

/// Today's reading: minutes, streak, notes, and the review waiting.
private struct TodayStats: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette

    var body: some View {
        let review = app.review
        VStack(alignment: .leading, spacing: 0) {
            Text("Today").sectionLabel(palette)
            HStack(alignment: .firstTextBaseline, spacing: 20) {
                stat("\(review.secondsToday.minutes)", "min read")
                stat("\(review.streak)", "day streak")
                stat("\(review.all.filter { $0.annotation.kind != .image }.count)", "notes")
            }
            .padding(.top, 8)

            SeriesChart(review.week.map { SeriesChart.Point(date: $0.day, value: $0.seconds / 60) },
                        unit: "minutes", height: 44, showsValueAxis: false)
                .padding(.top, 8)
                .frame(width: 150)

            Button { app.overlay = .review } label: {
                HStack(spacing: 6) {
                    Image(systemName: "rectangle.stack").font(.system(size: 11))
                    Text(review.due.isEmpty ? "Review is clear for today" : "\(review.due.count) highlight\(review.due.count == 1 ? "" : "s") to review")
                        .font(Typo.ui(12, weight: .medium))
                    if !review.due.isEmpty { Image(systemName: "arrow.right").font(.system(size: 9, weight: .semibold)) }
                }
                .foregroundStyle(review.due.isEmpty ? palette.tertiary : palette.accent)
            }
            .buttonStyle(.plain)
            .disabled(review.due.isEmpty)
            .padding(.top, 8)
        }
        .padding(.leading, 24)
        .frame(maxHeight: .infinity, alignment: .center)
        .overlay(alignment: .leading) { Rectangle().fill(palette.rule).frame(width: 0.5) }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(Typo.display(22, weight: .regular).monospacedDigit()).foregroundStyle(palette.ink)
            Text(label).font(Typo.ui(11)).foregroundStyle(palette.secondary)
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
            Text("Drop EPUB, PDF, MOBI or AZW3 files here,\nor paste a link to a paper or an article.")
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
                        .background(palette.accent, in: Capsule())
                }
                .buttonStyle(.plain)
                Button { app.overlay = .addLink } label: {
                    Text("Add from Link…")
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
