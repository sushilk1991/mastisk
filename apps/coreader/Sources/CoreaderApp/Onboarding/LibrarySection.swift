import CoreaderKit
import CoreaderUI
import SwiftUI

/// Where the library lives, in Settings and onboarding: a folder on this Mac, or the
/// library a Mastisk serves (kept as a mirror on this Mac).
struct LibrarySection: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: 10) {
            if app.mirror == nil { LibraryLocationRow() }
            MastiskLibraryRow()
        }
    }
}

/// "Use the library on <host>" when the connected Mastisk serves `/api/library/manifest`;
/// while in that mode, its state and the way back to this Mac's folder.
struct MastiskLibraryRow: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var offered: URL?
    @State private var switching = false

    var body: some View {
        if let mirror = app.mirror {
            row(title: "Library on \(mirror.host)", detail: mirror.statusLine,
                note: "Kept on this Mac at \((app.library.root.path as NSString).abbreviatingWithTildeInPath). Books download when you open them.",
                button: "Use This Mac") { await app.useThisMac() }
        } else if let offered {
            row(title: "Use the library on \(MastiskMirror.displayName(of: offered))", detail: "Mastisk there serves your reading library.",
                note: "Your books, highlights and reading place stay in step with your other devices. This Mac's folder is left as it is.",
                button: "Use It") { await app.useMastiskLibrary(offered) }
                .task(id: app.hub.baseURL) { await look() }
        } else {
            Color.clear.frame(height: 0).task(id: app.hub.baseURL) { await look() }
        }
    }

    private func row(title: String, detail: String, note: String, button: String, action: @escaping () async -> Void) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "externaldrive.connected.to.line.below").font(.system(size: 15)).foregroundStyle(palette.accent)
                .frame(width: 24).padding(.top, 2).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Typo.ui(13.5, weight: .semibold)).foregroundStyle(palette.ink)
                Text(detail).font(Typo.ui(12)).foregroundStyle(palette.secondary)
                Text(note).font(Typo.ui(11.5)).foregroundStyle(palette.tertiary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Button(button) {
                switching = true
                Task { await action(); switching = false }
            }
            .controlSize(.small).disabled(switching)
        }
        .padding(14)
        .background(palette.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(palette.rule, lineWidth: 0.5))
    }

    /// The connected Mastisk, if it is on another machine and serves the library routes.
    private func look() async {
        guard app.mirror == nil, let base = app.hub.baseURL, MastiskMirror.displayName(of: base) != "this Mac" else { offered = nil; return }
        let answer = try? await URLSessionHubTransport(baseURL: base).send(HubRequest(.get, "/api/library/manifest", timeout: 5))
        offered = answer?.isSuccess == true ? base : nil
    }
}
