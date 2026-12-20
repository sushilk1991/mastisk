import CoreaderKit
import CoreaderUI
import PDFKit
import SwiftUI

/// A PDF as a reflowed column: each page's text in the reading typeface, for a phone where
/// a page of small print will not fit. It is a reading view only; highlights and notes
/// belong to the pages view, which knows where on the page text sits.
struct PDFTextView: View {
    @Bindable var model: ReaderModel
    let document: PDFDocument
    @Environment(\.palette) private var palette
    @State private var texts: [Int: String] = [:]
    /// Pages on screen; the first of them is where the pages view will resume.
    @State private var visible: Set<Int> = []

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    ForEach(0..<document.pageCount, id: \.self) { index in
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Page \(index + 1)").font(Typo.ui(11, weight: .semibold)).foregroundStyle(palette.tertiary)
                            Text(texts[index] ?? " ")
                                .font(Self.font(model.prefs))
                                .lineSpacing(CGFloat(model.prefs.fontSize * (model.prefs.lineSpacing - 1)))
                                .foregroundStyle(palette.ink)
                                .textSelection(.enabled)
                        }
                        .id(index)
                        .task { await load(index) }
                        .onAppear { visible.insert(index); model.textPage = visible.min() ?? index }
                        .onDisappear { visible.remove(index); if let first = visible.min() { model.textPage = first } }
                    }
                }
                .padding(.horizontal, CGFloat(model.prefs.margin) + 4)
                .padding(.vertical, 12)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
            .background(palette.page)
            .onAppear { proxy.scrollTo(model.textPage, anchor: .top) }
            .onChange(of: model.textJump) { _, page in
                guard let page else { return }
                model.textJump = nil
                proxy.scrollTo(page, anchor: .top)
            }
        }
        .accessibilityIdentifier("pdf-text")
    }

    private func load(_ index: Int) async {
        guard texts[index] == nil, let raw = document.page(at: index)?.string else { return }
        texts[index] = Self.reflow(raw)
    }

    /// Lines to paragraphs: a line break inside a paragraph becomes a space, a hyphen at a
    /// line end joins the word, a blank line stays a paragraph break.
    static func reflow(_ raw: String) -> String {
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let joined = text
            .replacingOccurrences(of: "-\n", with: "")
            .replacingOccurrences(of: "\n\n", with: "\u{0}")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\u{0}", with: "\n\n")
        let result = joined.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.split(whereSeparator: { $0 == " " }).joined(separator: " ") }
            .joined(separator: "\n")
        return result.isEmpty ? "(No text on this page.)" : result
    }

    static func font(_ prefs: ReaderPrefs) -> Font {
        switch prefs.face {
        case .iowan: .custom("Iowan Old Style", size: prefs.fontSize)
        case .newYork: .system(size: prefs.fontSize, design: .serif)
        case .georgia: .custom("Georgia", size: prefs.fontSize)
        case .system: .system(size: prefs.fontSize)
        }
    }
}
