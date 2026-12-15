import CoreaderKit
import SwiftUI
import UniformTypeIdentifiers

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
    }
}

/// Shown in place of the library and notebook until a Coreader folder is chosen.
struct FolderPrompt: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "folder.badge.questionmark")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(palette.tertiary)
                .accessibilityHidden(true)
            Text(title)
                .font(Typo.display(22))
                .foregroundStyle(palette.ink)
            Text(message)
                .font(Typo.ui(15))
                .foregroundStyle(palette.secondary)
                .multilineTextAlignment(.center)
            ChooseFolderButton()
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.page)
    }

    private var title: String {
        if case .notReachable = app.libraryState { return "Folder not available" }
        return "Choose your Coreader folder"
    }

    private var message: String {
        if case .notReachable(let why) = app.libraryState { return why }
        return "Coreader keeps your books and notes as plain files in iCloud Drive. Pick the Coreader folder your Mac uses."
    }
}

/// The folder picker. The picked folder arrives security-scoped; `AppModel` keeps it.
struct ChooseFolderButton: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var isPicking = false

    var body: some View {
        // With a pinned (debug) library there is no folder to choose.
        if !app.libraryIsPinned { picker }
    }

    private var picker: some View {
        VStack(spacing: 8) {
            Button("Choose Folder…") { isPicking = true }
                .accessibilityIdentifier("choose-folder")
                .buttonStyle(.borderedProminent)
            if let error = app.folderError {
                Text(error)
                    .font(Typo.ui(13))
                    .foregroundStyle(palette.danger)
                    .multilineTextAlignment(.center)
            }
        }
        .fileImporter(isPresented: $isPicking, allowedContentTypes: [.folder]) { app.folderPicked($0.map { [$0] }) }
    }
}
