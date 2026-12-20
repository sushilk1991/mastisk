import CoreaderKit
import CoreaderUI
import SwiftUI

@main
struct CoreaderMobileApp: App {
    @State private var app = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ThemedRoot {
                RootView()
            }
            .environment(app)
            .task { await app.start() }
            .onOpenURL { url in
                // "Open in Coreader" from Files, Mail or Safari hands over the book itself.
                if url.isFileURL { app.importBooks(from: [url]) } else { app.handle(url: url) }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { Task { await app.foregrounded() } } else { Task { await app.backgrounded() } }
            }
        }
    }
}
