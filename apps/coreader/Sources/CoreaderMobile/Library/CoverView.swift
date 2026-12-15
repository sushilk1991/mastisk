import CoreaderKit
import ImageIO
import SwiftUI
import UIKit

/// A book's cover, loaded off the main thread and downsized. A cover that is still in
/// iCloud is asked for and a typographic card stands in until it arrives.
struct CoverView: View {
    let entry: BookEntry
    var width: CGFloat = 104

    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                placeholder
            }
        }
        .frame(width: width, height: width * 1.5)
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).stroke(palette.rule, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.12), radius: 3, y: 2)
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
        if CloudFiles.availability(of: url) != .local {
            CloudFiles.requestDownload(of: url)
            return
        }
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
