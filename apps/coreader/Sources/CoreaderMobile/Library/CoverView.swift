import CoreaderKit
import CoreaderUI
import ImageIO
import SwiftUI
import UIKit

/// A book's cover, loaded off the main thread and downsized. A typographic card stands in
/// until the cover has been synced from Mastisk.
struct CoverView: View {
    let entry: BookEntry
    var width: CGFloat = 104

    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var image: UIImage?

    var body: some View {
        // The cell is a fixed 2:3 so shelves line up; a cover shows whole at its own aspect
        // ratio, sitting on the bottom of the cell like a book on a shelf.
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit().framed()
            } else {
                placeholder.frame(width: width, height: width * 1.5).framed()
            }
        }
        .frame(width: width, height: width * 1.5, alignment: .bottom)
        .task(id: "\(entry.coverURL?.path ?? "")-\(app.libraryTick)") { await load() }
        .accessibilityHidden(true)
    }

    private var placeholder: some View {
        let hue = CoverHue.value(for: entry.id)
        return ZStack {
            Color(hue: hue, saturation: 0.25, brightness: 0.9)
            VStack(spacing: 6) {
                Text(entry.book.title)
                    .font(.system(size: width * 0.14, weight: .semibold, design: .serif))
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.6)
                    .lineLimit(5)
                if !entry.book.shortAuthors.isEmpty {
                    Text(entry.book.shortAuthors).font(.system(size: width * 0.1)).lineLimit(2)
                }
            }
            .foregroundStyle(.black.opacity(0.75))
            .padding(10)
        }
    }

    private func load() async {
        guard let url = entry.coverURL else { image = nil; return }
        guard FileManager.default.fileExists(atPath: url.path) else { image = nil; return }
        let target = width * 3
        image = await Task.detached(priority: .utility) { Self.downsample(url, maxPixel: target * 1.5) }.value
    }

    private nonisolated static func downsample(_ url: URL, maxPixel: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
    }
}

private extension View {
    func framed() -> some View { modifier(CoverFrame()) }
}

private struct CoverFrame: ViewModifier {
    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        content
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).stroke(palette.rule, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.12), radius: 3, y: 2)
    }
}

extension Book {
    /// "A. Author", "A and B" or "A et al." (the same short form as on the Mac).
    var shortAuthors: String {
        switch authors.count {
        case 0: ""
        case 1: authors[0]
        case 2: authors.joined(separator: " and ")
        default: "\(authors[0]) et al."
        }
    }
}
