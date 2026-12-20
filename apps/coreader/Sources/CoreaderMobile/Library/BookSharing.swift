import CoreaderKit
import SwiftUI
import UIKit

/// Sending a book out of Coreader: its file, its notes as Markdown, or both, through the system
/// share sheet (AirDrop, Files, Mail, another reader).
enum BookSharing {
    enum Kind { case bookAndNotes, book, notes }

    struct Payload: Identifiable {
        let id = UUID()
        let items: [URL]
    }

    /// The notes file exists and holds more than the front matter would.
    static func hasNotes(_ entry: BookEntry) -> Bool {
        ((try? entry.notesURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 0
    }

    /// The files to hand over, downloading the book first when it is not on this phone. Nil
    /// with a reason when it cannot be done.
    @MainActor
    static func prepare(_ kind: Kind, entry: BookEntry, app: AppModel) async -> (payload: Payload?, problem: String?) {
        var items: [URL] = []
        do {
            if kind != .notes { items.append(try await app.localFile(for: entry)) }
            if kind != .book, hasNotes(entry) { items.append(try notesCopy(of: entry)) }
        } catch {
            return (nil, kind == .notes ? error.localizedDescription : ReaderModel.fileProblem(error))
        }
        guard !items.isEmpty else { return (nil, "This book has no notes yet.") }
        return (Payload(items: items), nil)
    }

    /// `notes.md` as "<Title> notes.md": the share sheet shows the file name, and "notes.md" says nothing.
    private static func notesCopy(of entry: BookEntry) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("share-\(entry.id)", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let safe = entry.book.title.components(separatedBy: CharacterSet(charactersIn: "/:\\?*\"<>|")).joined(separator: " ")
        let copy = folder.appendingPathComponent("\(String(safe.prefix(80))) notes.md")
        try FileManager.default.copyItem(at: entry.notesURL, to: copy)
        return copy
    }
}

/// The system share sheet as a view, for `.sheet(item:)`.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [URL]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// Share actions for one book, as menu buttons. Used on the book page and on a cover's context menu.
struct BookShareButtons: View {
    let entry: BookEntry
    let onPrepare: (BookSharing.Kind) -> Void

    var body: some View {
        Button { onPrepare(.bookAndNotes) } label: { Label("Share Book and Notes", systemImage: "square.and.arrow.up") }
            .disabled(!BookSharing.hasNotes(entry))
        Button { onPrepare(.book) } label: { Label("Share Book File", systemImage: "book.closed") }
        Button { onPrepare(.notes) } label: { Label("Share Notes as Markdown", systemImage: "doc.plaintext") }
            .disabled(!BookSharing.hasNotes(entry))
    }
}
