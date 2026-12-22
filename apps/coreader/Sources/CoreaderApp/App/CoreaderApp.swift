import CoreaderKit
import CoreaderUI
import SwiftUI

@main
struct CoreaderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var app = AppModel()

    init() {
        // With the screen locked macOS never asks a background app for its first window.
        // Unattended runs ask for it themselves.
        if DebugHooks.isOffscreen {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                if NSApp.windows.allSatisfy({ !$0.isVisible }) { _ = NSApp.delegate?.applicationOpenUntitledFile?(NSApp) }
            }
        }
    }

    private var inMastisk: Bool { app.route == .home && app.section.needsMastisk }

    var body: some Scene {
        // A group, not a single Window: a single-window scene does not open when the app is
        // launched in the background. "New Window" is removed below, so there is only one.
        WindowGroup("Coreader", id: "main") {
            RootView()
                .environment(app)
                .frame(minWidth: 940, minHeight: 620)
                .onOpenURL { app.handle(url: $0) }
                .task {
                    delegate.app = app
                    DebugHooks.install { app.debug($0) }
                    await app.start()
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1320, height: 860)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add Books…") { app.importer.chooseFiles() }.keyboardShortcut("o", modifiers: .command)
                Button("Add from Link…") { app.overlay = .addLink }.keyboardShortcut("o", modifiers: [.command, .shift])
                Button("Find Books…") { app.overlay = .findBooks }.keyboardShortcut("f", modifiers: [.command, .option])
                Button("Import from Apple Books…") { app.overlay = .appleBooks }
            }
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { app.updater.check(byRequest: true) }
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { app.go(.settings) }.keyboardShortcut(",", modifiers: .command)
            }
            CommandMenu("Reading") {
                Button("Notebook") { app.go(.notebook) }.keyboardShortcut("n", modifiers: [.command, .shift])
                Button("Daily Review") { app.go(.review) }.keyboardShortcut("r", modifiers: [.command, .shift])
                Button("Notes Graph") { app.go(.graph) }.keyboardShortcut("g", modifiers: [.command, .shift])
                Divider()
                Button("Next Page") { app.reader?.nextPage() }.keyboardShortcut(.rightArrow, modifiers: .command).disabled(app.reader == nil)
                Button("Previous Page") { app.reader?.previousPage() }.keyboardShortcut(.leftArrow, modifiers: .command).disabled(app.reader == nil)
                Divider()
                Button("Bigger Text") { app.settings.fontSize = min(30, app.settings.fontSize + 1) }.keyboardShortcut("+", modifiers: .command)
                Button("Smaller Text") { app.settings.fontSize = max(13, app.settings.fontSize - 1) }.keyboardShortcut("-", modifiers: .command)
            }
            CommandGroup(replacing: .sidebar) {
                Button(app.showsSidebar ? "Hide Sidebar" : "Show Sidebar") { withAnimation(.easeInOut(duration: 0.2)) { app.showsSidebar.toggle() } }
                    .keyboardShortcut("s", modifiers: [.command, .control]).disabled(app.route != .home)
            }
            CommandMenu("Go") {
                ForEach(AppSection.numbered) { section in
                    Button(section.title) { app.go(section) }
                        .keyboardShortcut(KeyEquivalent(Character("\(section.shortcutNumber ?? 0)")), modifiers: .command)
                }
            }
            // Everything the Mastisk sections do is here too, so every action has a key and none needs the mouse.
            CommandMenu("Mastisk") {
                Button("Today") { app.go(.today) }.keyboardShortcut("h", modifiers: [.command, .shift])
                Divider()
                Button("Focus Input") { app.hub.focusInput() }.keyboardShortcut("l", modifiers: .command).disabled(!inMastisk)
                Button("Open First Article") { app.hub.openFirstArticle() }.keyboardShortcut("o", modifiers: [.command, .option]).disabled(!inMastisk)
                Button("Check Off First Open To-do") { Task { await app.hub.checkFirstOpenTask() } }
                    .keyboardShortcut(.return, modifiers: [.command, .option]).disabled(!inMastisk)
                Button("Sync Now") { Task { await app.hub.refresh(libraryRoot: app.library.root) } }
                    .keyboardShortcut("r", modifiers: .command).disabled(app.route != .home || app.hub.isSyncing)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor weak var app: AppModel?

    @MainActor func applicationDidFinishLaunching(_ notification: Notification) {
        // A second signal, in the Dock, that this is not the installed app.
        if AppPaths.isIsolated { NSApp.dockTile.badgeLabel = "TEST" }
    }

    /// Quitting waits for queued note and metadata writes: a note typed a second before
    /// ⌘Q must reach the file.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task { @MainActor in
            if let app { await app.prepareToQuit() } else { await WriteQueue.shared.drain(within: .seconds(8)) }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        @Bindable var app = app
        let palette = app.palette
        ZStack {
            palette.surface.ignoresSafeArea()
            switch app.route {
            case .home:
                Shell()
                    .transition(.opacity)
            case .reader:
                if let reader = app.reader {
                    ReaderView(reader: reader)
                        .id(reader.entry.id)
                        .transition(.opacity.combined(with: .scale(scale: 0.985)))
                }
            }
            if let notice = app.notice {
                NoticeView(notice: notice)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 44)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(10)
            }
        }
        .ignoresSafeArea()
        .background(CentredWindowButtons())
        .environment(\.palette, palette)
        .preferredColorScheme(app.theme.isDark ? .dark : .light)
        .tint(palette.accent)
        .animation(.spring(duration: 0.35), value: app.notice)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in app.didBecomeActive() }
        .onAppear { app.systemIsDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
        .onReceive(DistributedNotificationCenter.default().publisher(for: Notification.Name("AppleInterfaceThemeChangedNotification"))) { _ in
            // The app pins its own appearance, so ask the system directly.
            app.systemIsDark = UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
        }
        .sheet(item: $app.overlay) { overlay in
            Group {
                switch overlay {
                case .addLink: AddLinkView()
                case .findBooks: FindBooksSheet()
                case .appleBooks: FindBooksSheet(source: .appleBooks)
                }
            }
            .environment(app)
            .environment(\.palette, palette)
            .preferredColorScheme(app.theme.isDark ? .dark : .light)
        }
        .sheet(isPresented: Binding(get: { app.updater.isPresented }, set: { if !$0 { app.updater.dismiss() } })) {
            UpdateView()
                .environment(app)
                .environment(\.palette, palette)
                .preferredColorScheme(app.theme.isDark ? .dark : .light)
        }
        .sheet(item: $app.skillJob) { job in
            SkillBuilderView(job: job)
                .environment(app)
                .environment(\.palette, palette)
                .preferredColorScheme(app.theme.isDark ? .dark : .light)
        }
        .sheet(isPresented: Binding(get: { app.isLoaded && !app.hasOnboarded }, set: { if !$0 { app.hasOnboarded = true } })) {
            OnboardingView()
                .environment(app)
                .environment(\.palette, palette)
                .preferredColorScheme(app.theme.isDark ? .dark : .light)
                .interactiveDismissDisabled()
        }
        .confirmationDialog("Remove “\(app.confirmDelete?.book.title ?? "")” from your library?",
                            isPresented: Binding(get: { app.confirmDelete != nil }, set: { if !$0 { app.confirmDelete = nil } })) {
            Button("Move to Trash", role: .destructive) {
                if let entry = app.confirmDelete { app.delete(entry.id) }
                app.confirmDelete = nil
            }
            Button("Cancel", role: .cancel) { app.confirmDelete = nil }
        } message: {
            Text("The book, its notes and saved images move to the Trash together.")
        }
    }
}

/// Shown on every screen while the app runs on test data (`COREADER_SUPPORT` set), so it
/// cannot be taken for the installed app. It has a place in each bar, and is nothing otherwise.
struct TestDataTag: View {
    var body: some View {
        if AppPaths.isIsolated {
            Text("TEST DATA")
                .font(.system(size: 9, weight: .heavy)).tracking(0.6)
                .foregroundStyle(.white)
                .fixedSize()
                .padding(.horizontal, 7).frame(height: 16)
                .background(Color(hex: 0x9A3412), in: Capsule())
                .help("This window uses a test library and test settings, not your own.")
                .accessibilityLabel("Test data. This window uses a test library, not your own.")
        }
    }
}

/// Centres the window's close, minimise and zoom buttons on the 52-point bars the app draws.
/// (An empty toolbar would do it too, but then every scroll view reaches up under the bar and
/// takes its clicks.) AppKit puts them back whenever it lays the title bar out, so this
/// follows the title bar's own frame.
private struct CentredWindowButtons: NSViewRepresentable {
    final class Probe: NSView {
        private var watching: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            watching.forEach(NotificationCenter.default.removeObserver)
            watching = []
            guard let window, let bar = window.standardWindowButton(.closeButton)?.superview?.superview else { return }
            bar.postsFrameChangedNotifications = true
            for (name, object) in [(NSView.frameDidChangeNotification, bar as NSObject), (NSWindow.didResizeNotification, window),
                                   (NSWindow.didBecomeKeyNotification, window), (NSWindow.didExitFullScreenNotification, window)] {
                watching.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: nil) { [weak self] _ in
                    MainActor.assumeIsolated { self?.centre() }
                })
            }
            centre()
        }

        private func centre() {
            guard let window, !window.styleMask.contains(.fullScreen),
                  let bar = window.standardWindowButton(.closeButton)?.superview?.superview, let frame = bar.superview?.bounds else { return }
            let wanted = NSRect(x: 0, y: frame.height - Shell.barHeight, width: frame.width, height: Shell.barHeight)
            if bar.frame != wanted { bar.frame = wanted }
            var x: CGFloat = 20
            for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                guard let button = window.standardWindowButton(kind) else { continue }
                let origin = NSPoint(x: x, y: ((Shell.barHeight - button.frame.height) / 2).rounded())
                if button.frame.origin != origin { button.setFrameOrigin(origin) }
                x += button.frame.width + 9
            }
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {}
}

private struct NoticeView: View {
    let notice: AppModel.Notice
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 8) {
            if notice.isError { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Color(hex: 0xE2725B)) }
            Text(notice.text).font(Typo.ui(12.5, weight: .medium)).foregroundStyle(palette.page).lineLimit(3)
            if let title = notice.actionTitle, let action = notice.action {
                Button {
                    action()
                    if app.notice == notice { app.notice = nil }
                } label: {
                    Text(title).font(Typo.ui(12.5, weight: .bold)).foregroundStyle(palette.page)
                        .padding(.horizontal, 10).frame(height: 22)
                        .background(palette.page.opacity(0.18), in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.leading, 4)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(palette.ink.opacity(0.94), in: Capsule())
        .shadow(color: .black.opacity(0.2), radius: 12, y: 5)
        .frame(maxWidth: 560)
        .accessibilityAddTraits(.isStaticText)
    }
}
