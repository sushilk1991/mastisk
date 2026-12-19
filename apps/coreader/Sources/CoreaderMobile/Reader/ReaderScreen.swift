import CoreaderKit
import SwiftUI

struct ReaderScreen: View {
    @Bindable var model: ReaderModel
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scenePhase
    @State private var showsMenu = false

    var body: some View {
        let palette = model.palette
        ZStack {
            palette.page.ignoresSafeArea()
            // The bars overlay fixed margins, so showing or hiding them never re-flows the page.
            surface
                .padding(.top, 44)
                .padding(.bottom, 48)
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
        .statusBarHidden(!model.chromeVisible && model.phase == .ready)
        .preferredColorScheme(model.prefs.theme == .automatic ? nil : (model.prefs.theme.isDark ? .dark : .light))
        .task {
            model.scheme = scheme
            await model.start()
        }
        .onChange(of: scheme) { _, new in model.scheme = new }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { Task { await model.persist() } }
        }
        .confirmationDialog("Reader", isPresented: $showsMenu, titleVisibility: .hidden) {
            if !model.toc.isEmpty { Button("Contents") { model.sheet = .contents } }
            Button("Notes and highlights") { model.sheet = .notes }
            Button("Add a note here") { model.sheet = .newNote }
            if !model.isPDF { Button("Appearance") { model.sheet = .appearance } }
        }
        .sheet(item: $model.sheet) { sheet in
            ReaderSheetView(model: model, sheet: sheet)
                .environment(\.palette, palette)
                .presentationDetents([.medium, .large])
        }
    }

    // MARK: Surface

    @ViewBuilder
    private var surface: some View {
        if let web = model.web {
            WebReaderView(controller: web)
        } else if let pdf = model.pdf {
            PDFReaderView(controller: pdf)
        }
    }

    // MARK: Chrome

    @ViewBuilder
    private func chrome(_ palette: Palette) -> some View {
        let selecting = model.selection != nil
        VStack(spacing: 0) {
            if selecting && model.selectionIsLow {
                SelectionBar(model: model).transition(.move(edge: .top).combined(with: .opacity))
            } else if model.chromeVisible {
                topBar(palette).transition(.move(edge: .top).combined(with: .opacity))
            }
            Spacer()
            if let message = model.message {
                toast(message, palette)
            }
            if model.showsTurnHint, !selecting {
                turnHint(palette).transition(.opacity)
            }
            if selecting && !model.selectionIsLow {
                SelectionBar(model: model).transition(.move(edge: .bottom).combined(with: .opacity))
            } else if model.chromeVisible {
                bottomBar(palette).transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: model.chromeVisible)
        .animation(.easeInOut(duration: 0.2), value: model.selection != nil)
        .animation(.easeInOut(duration: 0.3), value: model.showsTurnHint)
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
            // A plain button that opens a dialog: a Menu left an unnamed inner button of its own
            // on iOS 27, so this is exactly one named element.
            Button { showsMenu = true } label: {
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
            ProgressView(value: model.fraction).tint(palette.accent)
                .accessibilityLabel("Reading progress")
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

/// Appears while text is selected: the colour dots highlight at once; Note also opens the
/// note for typing.
private struct SelectionBar: View {
    @Bindable var model: ReaderModel
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 10) {
            if let text = model.selection?.text {
                Text("“\(text.prefix(120))”")
                    .font(Typo.serif(14, italic: true))
                    .foregroundStyle(palette.secondary)
                    .lines(2)
            }
            HStack(spacing: 0) {
                ForEach(HighlightColor.allCases, id: \.self) { color in
                    HighlightDot(color: color, selected: model.lastColor == color) {
                        Task { await model.highlight(color) }
                    }
                }
                Spacer()
                Button {
                    Task { await model.highlight(model.lastColor, thenNote: true) }
                } label: {
                    Label("Note", systemImage: "square.and.pencil")
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("selection-note")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.bar)
    }
}
