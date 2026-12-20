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
                Button("Import from Apple Books…") { app.overlay = .appleBooks }
            }
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { app.updater.check(byRequest: true) }
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { app.overlay = .settings }.keyboardShortcut(",", modifiers: .command)
            }
            CommandMenu("Reading") {
                Button("Notebook") { app.openNotebook() }.keyboardShortcut("n", modifiers: [.command, .shift])
                Button("Daily Review") { app.overlay = .review }.keyboardShortcut("r", modifiers: [.command, .shift])
                Button("Notes Graph") { app.overlay = .graph }.keyboardShortcut("g", modifiers: [.command, .shift])
                Divider()
                Button("Next Page") { app.reader?.nextPage() }.keyboardShortcut(.rightArrow, modifiers: .command).disabled(app.reader == nil)
                Button("Previous Page") { app.reader?.previousPage() }.keyboardShortcut(.leftArrow, modifiers: .command).disabled(app.reader == nil)
                Divider()
                Button("Bigger Text") { app.settings.fontSize = min(30, app.settings.fontSize + 1) }.keyboardShortcut("+", modifiers: .command)
                Button("Smaller Text") { app.settings.fontSize = max(13, app.settings.fontSize - 1) }.keyboardShortcut("-", modifiers: .command)
            }
            // Everything the hub screen does is here too, so every action has a key and none needs the mouse.
            CommandMenu("Hub") {
                Button(app.route == .hub ? "Back to Library" : "Open Mastisk Hub") { app.route == .hub ? app.closeHub() : app.openHub() }
                    .keyboardShortcut("h", modifiers: [.command, .shift])
                Divider()
                ForEach(HubModel.Section.allCases) { section in
                    Button(section.title) { app.openHub(section) }
                        .keyboardShortcut(KeyEquivalent(Character("\(section.shortcutNumber)")), modifiers: .command)
                        .disabled(app.route != .hub)
                }
                Divider()
                Button("Focus Input") { app.hub.focusInput() }.keyboardShortcut("l", modifiers: .command).disabled(app.route != .hub)
                Button("Open First Article") { app.hub.openFirstArticle() }.keyboardShortcut("o", modifiers: [.command, .option]).disabled(app.route != .hub)
                Button("Check Off First Open Task") { Task { await app.hub.checkFirstOpenTask() } }
                    .keyboardShortcut(.return, modifiers: [.command, .option]).disabled(app.route != .hub)
                Button("Sync Now") { Task { await app.hub.refresh(libraryRoot: app.library.root) } }
                    .keyboardShortcut("r", modifiers: .command).disabled(app.route != .hub || app.hub.isSyncing)
                Button("Back to Library") { app.closeHub() }.keyboardShortcut("[", modifiers: .command).disabled(app.route != .hub)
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
            case .shelf:
                ShelfView()
                    .transition(.opacity)
            case .notebook:
                NotebookView()
                    .transition(.opacity)
            case .hub:
                HubView()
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
        .overlay(alignment: .topLeading) { if AppPaths.isIsolated { TestDataMarker() } }
        .ignoresSafeArea()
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
                case .review: ReviewView()
                case .graph: GraphView()
                case .settings: SettingsView()
                case .addLink: AddLinkView()
                case .appleBooks: AppleBooksSheet()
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
/// cannot be taken for the installed app. Sits under the window buttons, clear of the toolbars.
private struct TestDataMarker: View {
    var body: some View {
        Text("TEST DATA")
            .font(.system(size: 9, weight: .heavy)).tracking(0.8)
            .foregroundStyle(.white)
            .padding(.horizontal, 7).frame(height: 16)
            .background(Color(hex: 0x9A3412), in: Capsule())
            .padding(.leading, 10).padding(.top, 34)
            .help("This window uses a test library and test settings, not your own.")
            .accessibilityLabel("Test data. This window uses a test library, not your own.")
    }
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
