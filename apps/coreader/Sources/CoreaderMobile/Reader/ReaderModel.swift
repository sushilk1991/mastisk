import CoreaderKit
import CoreaderUI
import Foundation
import Observation
import SwiftUI
import UIKit

/// How the page looks. Saved on the phone, not in the library: it is a taste of this device.
struct ReaderPrefs: Codable, Equatable {
    var theme: ReaderTheme = .automatic
    var fontSize: Double = 18

    static let key = "reader.prefs.v1"

    static func load() -> ReaderPrefs {
        guard let data = UserDefaults.standard.data(forKey: key),
              let prefs = try? JSONDecoder().decode(ReaderPrefs.self, from: data) else { return ReaderPrefs() }
        return prefs
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key) }
    }

    /// The object `bridge.js` `applySettings` expects: one column, paged, phone margins.
    func webPayload(theme resolved: ReaderTheme, isArticle: Bool) -> [String: Any] {
        let p = resolved.palette.hex
        return [
            "dark": resolved.isDark,
            "ink": p["ink"]!, "accent": p["accent"]!, "selection": p["selection"]!, "rule": p["rule"]!,
            "fontFamily": "'Iowan Old Style', Palatino, Georgia, serif",
            // Saved articles always take the reading typeface: their own styling is the web's.
            "overrideFonts": isArticle,
            "fontSize": fontSize,
            "lineHeight": 1.55,
            "justify": false,
            "flow": "paginated",
            "animated": true,
            "columns": 1,
            "maxInlineSize": 680,
            "gap": 6,
            "margin": 24,
        ]
    }
}

/// One open book: its file, notes, position and the reader on screen.
@MainActor
@Observable
final class ReaderModel: Identifiable {
    enum Phase: Equatable {
        /// The book file is being fetched from Mastisk (or is about to open).
        case loading
        case failed(String)
        case ready
    }

    enum Sheet: Identifiable, Equatable {
        case notes, contents, appearance, newNote
        case annotation(String)

        var id: String {
            if case .annotation(let id) = self { return "annotation-\(id)" }
            return String(describing: self)
        }
    }

    let id = UUID()
    private(set) var entry: BookEntry
    private(set) var phase: Phase = .loading
    private(set) var annotations: [Annotation] = []
    private(set) var selection: SelectionDraft?
    /// The selection is in the lower half of the page, so its bar goes at the top, out of
    /// the way.
    private(set) var selectionIsLow = false
    private(set) var toc: [WebReaderEvent.TOCEntry] = []
    private(set) var fraction = 0.0
    private(set) var chapter = ""
    private(set) var pageLabel = ""
    var chromeVisible = true
    /// A quiet line on how to turn the page, shown the first time any book is opened.
    private(set) var showsTurnHint = false
    var sheet: Sheet?
    var message: String?
    var scheme: ColorScheme = .light {
        didSet { if scheme != oldValue { applyAppearance() } }
    }
    var prefs = ReaderPrefs.load() {
        didSet {
            prefs.save()
            applyAppearance()
        }
    }

    let web: WebReaderController?
    let pdf: PDFReaderController?

    private let writer: LibraryWriter
    /// Makes sure the book file is in the mirror, downloading it if not.
    private let fetchFile: @MainActor () async throws -> URL
    private let link: DeepLink?
    private let onBookChanged: @MainActor (BookEntry) -> Void
    private var currentLocator: Locator
    private var saveTask: Task<Void, Never>?
    private var started = false
    /// The person turned a page since the book opened or the position was last written. Only then is the position theirs to write: a reader that was open
    /// but not moved must never overwrite a newer position from another device.
    private var navigated = false
    /// Page reports from layout (opening, font size, a move sync made) are not the person's.
    private var settle = PageSettle()
    /// Opened at a link target: the page shown is a look-up, not the reading position, until
    /// the person turns a page.
    private var isLookUp: Bool
    /// `book.json`'s position as last read or written, to tell when sync brought a new one.
    private var diskLocation: Locator?
    /// Bumped by every change this reader makes to `annotations`, so a reload that raced
    /// with one is read again rather than undoing it.
    private var edits = 0
    /// A link by fraction only (`coreader://open?book=…&at=0.4`) has no CFI to restore: go
    /// there once the book has first been shown.
    private var pendingFraction: Double?

    init(entry: BookEntry, link: DeepLink?, writer: LibraryWriter, fetchFile: @escaping @MainActor () async throws -> URL, onBookChanged: @escaping @MainActor (BookEntry) -> Void) {
        self.entry = entry
        self.link = link
        isLookUp = link?.isLookUp ?? false
        self.writer = writer
        self.fetchFile = fetchFile
        self.onBookChanged = onBookChanged
        currentLocator = entry.book.location ?? Locator(fraction: Book.clampedFraction(entry.book.progress))
        fraction = Book.clampedFraction(entry.book.progress)
        if entry.book.format == .pdf {
            pdf = PDFReaderController()
            web = nil
        } else {
            web = WebReaderController()
            pdf = nil
        }
    }

    var palette: Palette { prefs.theme.resolved(scheme).palette }
    var title: String { entry.book.title }
    var isPDF: Bool { pdf != nil }

    // MARK: Opening

    func start() async {
        guard !started else { return }
        started = true
        phase = .loading
        do {
            _ = try await fetchFile()
        } catch {
            started = false
            // Cancel closes the reader; nothing to say then.
            if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
            phase = .failed(Self.fileProblem(error))
            return
        }
        do {
            annotations = try await writer.annotations(of: entry)
        } catch {
            // Reading goes on; the notes panel says why it is empty.
            message = error.localizedDescription
        }
        // Opening writes nothing: `lastOpenedAt` decides whose position wins, so only a page
        // the person turns to (persist) may stamp it. Stamping at open let a phone that had
        // not synced yet push its older page over the one another device just saved.
        diskLocation = entry.book.location
        openDocument()
    }

    func retry() async { await start() }

    static func fileProblem(_ error: Error) -> String {
        if let hub = error as? HubError {
            switch hub {
            case .unreachable: return "This book has not been downloaded yet. Connect to your Mastisk to open it."
            case .http(404, _): return "Mastisk does not have this book's file."
            default: return HubErrorText.message(for: hub)
            }
        }
        return error.localizedDescription
    }

    private func openDocument() {
        var start = entry.book.location
        switch link {
        case .location(_, let locator)?: start = locator
        case .annotation(_, let id)?: start = annotations.first { $0.id == id }?.locator ?? start
        default: break
        }
        currentLocator = start ?? currentLocator
        let byFraction = start.flatMap { $0.cfi == nil && $0.page == nil && $0.fraction > 0 ? $0.fraction : nil }
        if let web {
            pendingFraction = byFraction
            web.onEvent = { [weak self] in self?.handle($0) }
            web.open(file: entry.fileURL, lastCFI: start?.cfi, marks: annotations.compactMap(mark(for:)), settings: webSettings)
        } else if let pdf {
            pdf.onEvent = { [weak self] in self?.handle($0) }
            pdf.open(file: entry.fileURL, page: start?.page, fraction: byFraction, annotations: annotations)
        }
    }

    private var webSettings: [String: Any] {
        prefs.webPayload(theme: prefs.theme.resolved(scheme), isArticle: entry.book.format == .article)
    }

    private func applyAppearance() {
        guard phase == .ready else { return }
        web?.apply(settings: webSettings)
    }

    // MARK: Events

    private func handle(_ event: WebReaderEvent) {
        switch event {
        case .ready:
            break
        case .opened(_, let toc):
            self.toc = toc
            phase = .ready
            presentTurnHint()
        case .openFailed(let reason):
            phase = .failed(reason)
        case .relocated(let cfi, let fraction, let chapter, let page):
            if let target = pendingFraction {
                pendingFraction = nil
                web?.go(toFraction: target)
            }
            // Selecting text makes the page report where it is, too: that is not a page turn.
            // A different page leaves the selection behind, so drop it.
            if selection != nil, cfi != currentLocator.cfi {
                web?.clearSelection()
                selection = nil
            }
            relocated(Locator(cfi: cfi, fraction: fraction, label: chapter.isEmpty ? nil : chapter), chapter: chapter, pageLabel: page.isEmpty ? "" : "p. \(page)")
        case .selection(let text, let cfi, let chapter, let fraction, let anchorY):
            selection = SelectionDraft(text: text, locator: Locator(cfi: cfi, fraction: fraction, label: chapter.isEmpty ? nil : chapter), chapter: chapter)
            selectionIsLow = anchorY > 0.5
        case .selectionCleared:
            selection = nil
        case .annotationTapped(let id):
            sheet = .annotation(id)
        case .tap(let x):
            tapped(x: x)
        case .externalLink(let url):
            UIApplication.shared.open(url)
        }
    }

    private func handle(_ event: PDFReaderEvent) {
        switch event {
        case .opened:
            phase = .ready
            presentTurnHint()
        case .openFailed(let reason):
            phase = .failed(reason)
        case .relocated(let page, let count):
            selection = nil
            relocated(Locator.pdfPage(page, of: count), chapter: "", pageLabel: "Page \(page + 1) of \(count)")
        case .selection(let draft, let anchorY):
            selection = draft
            selectionIsLow = anchorY > 0.5
        case .selectionCleared:
            selection = nil
        case .tap(let x):
            tapped(x: x)
        case .annotationTapped(let id):
            sheet = .annotation(id)
        }
    }

    private static let turnHintKey = "reader.turnHintShown"

    private func presentTurnHint() {
        guard !UserDefaults.standard.bool(forKey: Self.turnHintKey) else { return }
        UserDefaults.standard.set(true, forKey: Self.turnHintKey)
        showsTurnHint = true
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(7))
            self?.showsTurnHint = false
        }
    }

    private func tapped(x: Double) {
        showsTurnHint = false
        if x < 0.22 { previousPage() } else if x > 0.78 { nextPage() } else { chromeVisible.toggle() }
    }

    private func relocated(_ locator: Locator, chapter: String, pageLabel: String) {
        currentLocator = locator
        fraction = Book.clampedFraction(locator.fraction)
        self.chapter = chapter
        self.pageLabel = pageLabel
        if settle.isPersonMove(now: Date()) {
            navigated = true
            isLookUp = false
        }
        guard navigated else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            await self?.persist()
        }
    }

    /// Writes the reading position to `book.json` as it is now.
    func persist() async {
        guard phase == .ready, navigated else { return }
        navigated = false
        do {
            entry = try await writer.recordPosition(currentLocator, in: entry)
            diskLocation = entry.book.location
            onBookChanged(entry)
        } catch {
            navigated = true
            message = error.localizedDescription
        }
    }

    // MARK: Sync

    /// Files in the library changed under the open book (a sync brought what another device
    /// wrote): show its notes and highlights as they are now, and, if the person has not
    /// moved since opening, go to the position the other device left.
    func libraryChanged() async {
        guard phase == .ready else { return }
        for _ in 0..<3 {
            let seen = edits
            guard let fresh = try? await writer.annotations(of: entry) else { break }
            if seen == edits { adopt(fresh); break }
        }
        guard let book = try? await writer.currentBook(entry) else { return }
        let before = diskLocation
        diskLocation = book.location
        entry = BookEntry(book: book, folder: entry.folder)
        onBookChanged(entry)
        guard !navigated, !isLookUp, let place = book.location, !Self.sameSpot(place, before), !Self.sameSpot(place, currentLocator) else { return }
        settle.expectMove(now: Date())
        currentLocator = place
        fraction = Book.clampedFraction(place.fraction)
        if let cfi = place.cfi { web?.go(toCFI: cfi) } else if let page = place.page { pdf?.go(toPage: page) } else { web?.go(toFraction: place.fraction) }
    }

    private func adopt(_ fresh: [Annotation]) {
        let ids = Set(fresh.map(\.id))
        for gone in annotations where !ids.contains(gone.id) { forget(gone.id) }
        for annotation in fresh where !annotations.contains(annotation) { upsert(annotation) }
    }

    private static func sameSpot(_ a: Locator, _ b: Locator?) -> Bool {
        guard let b else { return false }
        if let x = a.cfi, let y = b.cfi { return x == y }
        if let x = a.page, let y = b.page { return x == y }
        return abs(a.fraction - b.fraction) < 1e-6
    }

    /// Called when the reader closes: the pending save must not be lost.
    func finish() async {
        saveTask?.cancel()
        await persist()
    }

    // MARK: Navigation

    func nextPage() { showsTurnHint = false; web?.next(); pdf?.next() }
    func previousPage() { showsTurnHint = false; web?.previous(); pdf?.previous() }

    func go(to item: WebReaderEvent.TOCEntry) {
        web?.go(toHref: item.href)
        sheet = nil
    }

    func go(to annotation: Annotation) {
        if let cfi = annotation.locator.cfi { web?.go(toCFI: cfi) }
        if let page = annotation.locator.page { pdf?.go(toPage: page) }
        sheet = nil
    }

    // MARK: Notes

    var lastColor: HighlightColor {
        get { UserDefaults.standard.string(forKey: "highlight.lastColor").flatMap(HighlightColor.init(rawValue:)) ?? .yellow }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "highlight.lastColor") }
    }

    func highlight(_ color: HighlightColor) async {
        guard let selection else { return }
        lastColor = color
        do {
            let made = try await writer.highlight(selection, color: color, in: entry)
            upsert(made)
            web?.clearSelection()
            pdf?.clearSelection()
            self.selection = nil
        } catch {
            message = error.localizedDescription
        }
    }

    func edit(_ id: String, _ change: AnnotationChange) async {
        do {
            if let updated = try await writer.change(id, in: entry, change) {
                upsert(updated)
            } else {
                forget(id)
                message = "That note was removed on another device."
            }
        } catch {
            message = error.localizedDescription
        }
    }

    func delete(_ id: String) async {
        do {
            try await writer.remove(id, from: entry)
            forget(id)
        } catch {
            message = error.localizedDescription
        }
    }

    /// Where a note being written will sit: the selected text if there is some, else the page.
    struct NoteDraft: Equatable {
        var selection: SelectionDraft?
        var place: String
    }

    private(set) var noteDraft: NoteDraft?

    /// Opens the note sheet. Nothing is written until Save: a note on a selection also
    /// highlights it then, so Cancel leaves the book untouched.
    func beginNote() {
        noteDraft = NoteDraft(selection: selection, place: [chapter, pageLabel].filter { !$0.isEmpty }.joined(separator: " · "))
        sheet = .newNote
    }

    func saveNote(_ text: String) async {
        guard let text = CaptureText.cleaned(text), let draft = noteDraft else { return }
        noteDraft = nil
        do {
            if let selection = draft.selection {
                let made = try await writer.highlight(selection, color: lastColor, note: text, in: entry)
                upsert(made)
                web?.clearSelection()
                pdf?.clearSelection()
                self.selection = nil
            } else {
                upsert(try await writer.addNote(text, to: entry))
            }
        } catch {
            message = error.localizedDescription
        }
    }

    private func upsert(_ annotation: Annotation) {
        edits += 1
        if let index = annotations.firstIndex(where: { $0.id == annotation.id }) {
            annotations[index] = annotation
        } else {
            annotations.append(annotation)
        }
        annotations.sort { ($0.locator.fraction, $0.createdAt) < ($1.locator.fraction, $1.createdAt) }
        if let mark = mark(for: annotation) { web?.update(mark) }
        pdf?.update(annotation)
    }

    private func forget(_ id: String) {
        edits += 1
        annotations.removeAll { $0.id == id }
        web?.removeAnnotation(id: id)
        pdf?.remove(id: id)
    }

    private func mark(for annotation: Annotation) -> WebReaderController.Mark? {
        guard annotation.kind == .highlight, let cfi = annotation.locator.cfi else { return nil }
        return .init(id: annotation.id, cfi: cfi, color: annotation.color, hasNote: !annotation.note.isEmpty)
    }
}
