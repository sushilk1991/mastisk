import CoreaderKit
import CoreaderUI
import SwiftUI
import SafariServices

/// The shell: one navigation model for iPhone and iPad. Compact width gets a tab bar (four
/// sections and More), regular width a sidebar listing every section. Both read `AppSection`
/// and show `SectionRouter`; the reader, web page and link alert sit above either.
struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        @Bindable var app = app
        Group {
            if sizeClass == .regular { SidebarShell() } else { TabShell() }
        }
        .fullScreenCover(item: $app.session) { session in
            ReaderScreen(model: session)
                // A question about a selection opens over the book, which stays where it was.
                .sheet(isPresented: $app.askSheet) { AskSheet().environment(\.palette, session.palette) }
        }
        .sheet(item: $app.webPage) { SafariView(url: $0.url).ignoresSafeArea() }
        .sheet(item: $app.importSession) { BookImportSheet(session: $0).environment(\.palette, palette) }
        .alert("Switch to a different Mastisk?", isPresented: Binding(get: { app.serverSwitch != nil }, set: { _ in }), presenting: app.serverSwitch) { change in
            Button("Discard \(change.pending == 1 ? "1 change" : "\(change.pending) changes") and switch", role: .destructive) {
                Task { await app.discardChangesAndSwitch() }
            }
            Button("Keep the old server", role: .cancel) { Task { await app.keepOldServer() } }
        } message: { change in
            Text("This phone's library came from \(change.oldHost), and \(change.pending == 1 ? "1 change" : "\(change.pending) changes") (notes, highlights or books) never reached it. Switching to \(change.newAddress) replaces the library on this phone, so they would be lost. Keep the old server to let them send first.")
        }
        .sheet(item: $app.hubSheet) { sheet in
            switch sheet {
            case .capture: SectionRouter(section: .capture).environment(\.palette, palette)
            case .sync: SyncView().environment(\.palette, palette)
            }
        }
        .alert("Link", isPresented: Binding(get: { app.linkNotice != nil }, set: { if !$0 { app.linkNotice = nil } })) {
            Button("OK") { app.linkNotice = nil }
        } message: {
            Text(app.linkNotice ?? "")
        }
    }
}

/// A section inside the stack the shell owns, with the destinations every push can reach.
private struct SectionStack: View {
    let section: AppSection
    @Environment(AppModel.self) private var app

    var body: some View {
        NavigationStack(path: Binding(get: { app.paths[section] ?? [] }, set: { app.paths[section] = $0 })) {
            SectionRouter(section: section)
                .navigationDestination(for: AppRoute.self) { RouteDestination(route: $0) }
        }
    }
}

private struct TabShell: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        TabView(selection: tab) {
            ForEach(AppSection.tabs) { section in
                Tab(section.title, systemImage: section.symbol, value: section) {
                    SectionStack(section: section)
                }
                // Sync problems show on Today, where the Sync button lives.
                .badge(section == .today ? app.hubStatus?.failedCount ?? 0 : 0)
            }
            Tab(AppSection.more.title, systemImage: AppSection.more.symbol, value: AppSection.more) {
                MoreStack()
            }
        }
    }

    /// Any section without a tab is shown under More.
    private var tab: Binding<AppSection> {
        Binding(get: { AppSection.tabs.contains(app.section) ? app.section : .more },
                set: { app.section = $0 })
    }
}

/// The More tab: its list, and whichever section was picked from it pushed on top.
private struct MoreStack: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        NavigationStack(path: path) {
            MoreView()
                .navigationDestination(for: AppRoute.self) { RouteDestination(route: $0) }
        }
    }

    private var path: Binding<[AppRoute]> {
        Binding(
            get: {
                let section = app.section
                if AppSection.tabs.contains(section) || section == .more { return [] }
                return [.section(section)] + (app.paths[section] ?? [])
            },
            set: { routes in
                guard case .section(let section)? = routes.first else { app.section = .more; return }
                app.section = section
                app.paths[section] = Array(routes.dropFirst())
            })
    }
}

private struct SidebarShell: View {
    @Environment(AppModel.self) private var app
    @State private var columns = NavigationSplitViewVisibility.all

    /// The sidebar has no More row, so it shows Today for a section chosen on the phone layout.
    private var current: AppSection { app.section == .more ? .today : app.section }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            List(selection: Binding<AppSection?>(get: { current }, set: choose)) {
                ForEach(AppSection.groups) { group in
                    Section(group.title) {
                        ForEach(group.sections) { section in
                            Label(section.title, systemImage: section.symbol)
                                .badge(section == .today ? app.hubStatus?.failedCount ?? 0 : 0)
                                .tag(section)
                                .accessibilityIdentifier("sidebar-\(section.rawValue)")
                        }
                    }
                }
            }
            .navigationTitle("Coreader")
        } detail: {
            SectionStack(section: current).id(current)
        }
    }

    private func choose(_ section: AppSection?) {
        guard let section else { return }
        if section.isSheet { app.hubSheet = .capture } else { app.section = section }
    }
}

/// Shown in place of the library and notebook until the first sync from Mastisk worked.
struct ConnectPrompt: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var typed = ""
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "network")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(palette.tertiary)
                .accessibilityHidden(true)
            Text("Connect to your Mastisk")
                .font(Typo.display(22))
                .foregroundStyle(palette.ink)
            Text("Coreader keeps your books and notes on your Mastisk. Enter its address, such as my-mac.example.ts.net:8443. Tailscale must be on for this phone.")
                .font(Typo.ui(15))
                .foregroundStyle(palette.secondary)
                .multilineTextAlignment(.center)
            Card(padding: 10) {
                TextField("Address", text: $typed, prompt: Text("my-mac.example.ts.net:8443").foregroundStyle(palette.secondary))
                    .accessibilityIdentifier("connect-address")
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    .onSubmit { connect() }
            }
            if let text = problem ?? app.libraryProblem {
                Text(text)
                    .font(Typo.ui(13))
                    .foregroundStyle(palette.danger)
                    .multilineTextAlignment(.center)
            }
            Button(action: connect) {
                HStack(spacing: 8) {
                    if app.isConnecting { ProgressView() }
                    Text("Connect")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(app.isConnecting || typed.trimmingCharacters(in: .whitespaces).isEmpty)
            .accessibilityIdentifier("connect-button")
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.page)
        .onAppear {
            // The built-in address, if any, is offered; the person only has to press Connect.
            if typed.isEmpty { typed = app.manualAddress.isEmpty ? (app.hubAddress.address?.url.absoluteString ?? "") : app.manualAddress }
        }
    }

    private func connect() {
        problem = nil
        Task { problem = await app.connect(typed) }
    }
}

/// A web page from a link, in the system's in-app browser.
struct WebPage: Identifiable, Equatable {
    let url: URL
    var id: URL { url }
}

struct SafariView: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController { SFSafariViewController(url: url) }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
