import CoreaderKit
import SwiftUI
import SafariServices

struct RootView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        TabView(selection: $app.tab) {
            LibraryView()
                .tabItem { Label("Library", systemImage: "books.vertical") }
                .tag(AppTab.library)
            NotebookView()
                .tabItem { Label("Notebook", systemImage: "highlighter") }
                .tag(AppTab.notebook)
            HubHomeView()
                .tabItem { Label("Mastisk", systemImage: "sparkles") }
                .tag(AppTab.mastisk)
                .badge(app.hubStatus?.failedCount ?? 0)
            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag(AppTab.settings)
        }
        .fullScreenCover(item: $app.session) { session in
            ReaderScreen(model: session)
        }
        .sheet(item: $app.webPage) { SafariView(url: $0.url).ignoresSafeArea() }
        .alert("Link", isPresented: Binding(get: { app.linkNotice != nil }, set: { if !$0 { app.linkNotice = nil } })) {
            Button("OK") { app.linkNotice = nil }
        } message: {
            Text(app.linkNotice ?? "")
        }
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
            TextField("Address", text: $typed, prompt: Text("my-mac.example.ts.net:8443").foregroundStyle(palette.secondary))
                .accessibilityIdentifier("connect-address")
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .submitLabel(.go)
                .onSubmit { connect() }
                .padding(10)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 10))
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
