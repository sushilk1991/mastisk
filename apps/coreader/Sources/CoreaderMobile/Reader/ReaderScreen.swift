import CoreaderKit
import CoreaderUI
import SwiftUI

struct ReaderScreen: View {
    @Bindable var model: ReaderModel
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let palette = model.palette
        ZStack {
            palette.page.ignoresSafeArea()
            // The bars overlay fixed margins, so showing or hiding them never re-flows the page.
            surface
                .padding(.top, model.fullScreen ? 6 : 44)
                .padding(.bottom, model.fullScreen ? 6 : 48)
            switch model.phase {
            case .ready:
                chrome(palette)
            case .loading:
                loadingCover(palette)
            case .failed(let reason):
                overlayMessage(palette, reason, busy: false, retry: true)
            }
        }
        .environment(\.palette, palette)
        .tint(palette.accent)
        .statusBarHidden((model.fullScreen || !model.chromeVisible) && model.phase == .ready)
        .persistentSystemOverlays(model.fullScreen && !model.chromeVisible ? .hidden : .automatic)
        .preferredColorScheme(model.prefs.theme == .automatic ? nil : (model.prefs.theme.isDark ? .dark : .light))
        .task {
            model.scheme = scheme
            await model.start()
        }
        .onChange(of: scheme) { _, new in model.scheme = new }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { Task { await model.persist() } }
        }
        .background(keyboardTurns)
        .confirmationDialog("Delete this highlight and its note?", isPresented: Binding(
            get: { model.confirmingDelete != nil }, set: { if !$0 { model.confirmingDelete = nil } }), titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let id = model.confirmingDelete { Task { await model.delete(id) } }
                model.confirmingDelete = nil
            }
        }
        .sheet(item: $model.sheet) { sheet in
            ReaderSheetView(model: model, sheet: sheet)
                .environment(\.palette, palette)
                .presentationDetents([.medium, .large])
        }
    }

    /// Arrow keys and space turn the page on an iPad with a keyboard.
    private var keyboardTurns: some View {
        ZStack {
            Button("Next page") { model.nextPage() }.keyboardShortcut(.rightArrow, modifiers: [])
            Button("Next page") { model.nextPage() }.keyboardShortcut(.space, modifiers: [])
            Button("Next page") { model.nextPage() }.keyboardShortcut(.downArrow, modifiers: [])
            Button("Previous page") { model.previousPage() }.keyboardShortcut(.leftArrow, modifiers: [])
            Button("Previous page") { model.previousPage() }.keyboardShortcut(.space, modifiers: .shift)
            Button("Previous page") { model.previousPage() }.keyboardShortcut(.upArrow, modifiers: [])
            Button("Full screen") { model.toggleFullScreen() }.keyboardShortcut("f", modifiers: [.command, .control])
        }
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: Surface

    @ViewBuilder
    private var surface: some View {
        if let web = model.web {
            WebReaderView(controller: web)
                .overlay { ReaderMarkBar(model: model) }
        } else if let pdf = model.pdf {
            ZStack {
                PDFReaderView(controller: pdf)
                    .overlay { ReaderMarkBar(model: model) }
                if model.textMode, let document = pdf.document {
                    PDFTextView(model: model, document: document)
                }
            }
        }
    }

    // MARK: Chrome

    @ViewBuilder
    private func chrome(_ palette: Palette) -> some View {
        VStack(spacing: 0) {
            if model.chromeVisible && !model.barVisible {
                topBar(palette).transition(.move(edge: .top).combined(with: .opacity))
            }
            Spacer()
            if let message = model.message {
                toast(message, palette)
            }
            if model.showsTurnHint, !model.barVisible {
                turnHint(palette).transition(.opacity)
            }
            if let flash = model.pageFlash, !model.chromeVisible, !model.barVisible {
                pageFlash(flash, palette).transition(.opacity)
            }
            if model.chromeVisible && !model.barVisible {
                bottomBar(palette).transition(.move(edge: .bottom).combined(with: .opacity))
            } else if !model.fullScreen {
                quietFooter(palette)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: model.chromeVisible)
        .animation(.easeInOut(duration: 0.2), value: model.barVisible)
        .animation(.easeInOut(duration: 0.3), value: model.showsTurnHint)
        .animation(.easeInOut(duration: 0.2), value: model.pageFlash)
    }

    /// Where the page turn landed, for a moment, while the bars are away.
    private func pageFlash(_ text: String, _ palette: Palette) -> some View {
        Text(text)
            .font(Typo.ui(13, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(palette.ink)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(palette.raised, in: Capsule())
            .overlay(Capsule().stroke(palette.rule, lineWidth: 0.5))
            .padding(.bottom, 6)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .accessibilityIdentifier("reader-page-flash")
    }

    /// Where you are, kept faintly in view while the controls are away.
    private func quietFooter(_ palette: Palette) -> some View {
        Text([model.chapter, model.pageLabel].filter { !$0.isEmpty }.joined(separator: " · "))
            .font(Typo.ui(11))
            .foregroundStyle(palette.tertiary)
            .lines(1)
            .padding(.horizontal, 24)
            .frame(height: 34)
            .frame(maxWidth: .infinity)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// Shown once. It never takes touches, so the first tap or swipe still turns the page.
    private func turnHint(_ palette: Palette) -> some View {
        Text("Tap the left or right edge, or swipe, to turn the page. Tap the middle for controls.")
            .font(Typo.ui(13))
            .foregroundStyle(palette.ink)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(palette.raised, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(palette.rule, lineWidth: 0.5))
            .padding(.horizontal, 24)
            .padding(.bottom, 8)
            .allowsHitTesting(false)
            .accessibilityIdentifier("reader-turn-hint")
    }

    private func topBar(_ palette: Palette) -> some View {
        HStack(spacing: 12) {
            Button {
                Task {
                    await model.finish()
                    app.closeReader()
                }
            } label: {
                Image(systemName: "chevron.down").font(.body.weight(.semibold)).tapTarget()
            }
            .accessibilityLabel("Close book")
            .accessibilityIdentifier("reader-close")
            Text(model.title)
                .font(Typo.display(15))
                .foregroundStyle(palette.ink)
                .lines(1)
                .frame(maxWidth: .infinity)
                .accessibilityAddTraits(.isHeader)
            Button { model.toggleFullScreen() } label: {
                Image(systemName: model.fullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    .font(.body.weight(.semibold)).tapTarget()
            }
            .accessibilityLabel(model.fullScreen ? "Exit full screen" : "Full screen")
            .accessibilityIdentifier("reader-fullscreen")
            Menu {
                if !model.toc.isEmpty || !model.outline.isEmpty || model.isPDF {
                    Button { model.sheet = .contents } label: { Label(model.isPDF ? "Pages and Outline" : "Contents", systemImage: "list.bullet") }
                }
                Button { model.sheet = .notes } label: { Label("Notes", systemImage: "highlighter") }
                Button { model.beginNote() } label: { Label("Add Note", systemImage: "square.and.pencil") }
                Button { model.sheet = .appearance } label: { Label("Appearance", systemImage: "textformat.size") }
                if model.isPDF {
                    Button { model.toggleTextMode() } label: {
                        Label(model.textMode ? "Show Pages" : "Reflow as Text", systemImage: model.textMode ? "doc" : "text.alignleft")
                    }
                    .accessibilityIdentifier("reader-text-mode")
                }
            } label: {
                Image(systemName: "ellipsis.circle").font(.title3).tapTarget()
            }
            .accessibilityLabel("Reader menu")
            .accessibilityIdentifier("reader-menu")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func bottomBar(_ palette: Palette) -> some View {
        VStack(spacing: 6) {
            if model.isPDF && model.pageCount > 1 {
                Slider(value: Binding(get: { Double(model.currentPage) }, set: { model.scrub(toPage: Int($0.rounded())) }),
                       in: 0...Double(model.pageCount - 1), step: 1)
                    .tint(palette.accent)
                    .accessibilityLabel("Page")
                    .accessibilityValue(model.pageLabel)
                    .accessibilityIdentifier("reader-scrubber")
            } else {
                ProgressView(value: model.fraction).tint(palette.accent)
                    .accessibilityLabel("Reading progress")
            }
            HStack {
                Text([model.chapter, model.pageLabel].filter { !$0.isEmpty }.joined(separator: " · "))
                    .lines(1)
                    .accessibilityIdentifier("reader-position")
                Spacer()
                Text("\(ProgressText.percent(model.fraction))%")
                    .accessibilityIdentifier("reader-percent")
            }
            .font(Typo.ui(12))
            .foregroundStyle(palette.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func toast(_ text: String, _ palette: Palette) -> some View {
        HStack {
            Text(text).font(Typo.ui(13)).foregroundStyle(palette.ink)
            Spacer()
            Button("Dismiss") { model.message = nil }.font(Typo.ui(13, weight: .semibold))
        }
        .padding(12)
        .background(palette.raised, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(palette.rule, lineWidth: 0.5))
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    /// While the book downloads: what it is, and a way out.
    private func loadingCover(_ palette: Palette) -> some View {
        ZStack {
            palette.page.ignoresSafeArea()
            VStack(spacing: 16) {
                CoverView(entry: model.entry, width: 120)
                Text(model.title)
                    .font(Typo.display(20, weight: .semibold))
                    .foregroundStyle(palette.ink)
                    .multilineTextAlignment(.center)
                ProgressView()
                Text("Opening…")
                    .font(Typo.ui(14))
                    .foregroundStyle(palette.secondary)
                Button("Cancel") { app.closeReader() }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("reader-cancel")
            }
            .padding(32)
        }
        .accessibilityIdentifier("reader-loading")
    }

    private func overlayMessage(_ palette: Palette, _ text: String, busy: Bool, retry: Bool = false) -> some View {
        ZStack {
            palette.page.ignoresSafeArea()
            VStack(spacing: 16) {
                if busy { ProgressView() }
                Text(text)
                    .font(Typo.ui(15))
                    .foregroundStyle(palette.secondary)
                    .multilineTextAlignment(.center)
                if retry { Button("Try again") { Task { await model.retry() } }.buttonStyle(.bordered) }
                Button("Close") { app.closeReader() }
            }
            .padding(32)
        }
    }
}
