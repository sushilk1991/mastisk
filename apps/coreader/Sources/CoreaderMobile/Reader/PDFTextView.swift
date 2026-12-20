import CoreaderKit
import CoreaderUI
import PDFKit
import SwiftUI

/// A PDF as reflowed text: each page's text in the reading typeface, for a phone where a page
/// of small print will not fit. With Swipe (`ReaderPrefs.flow`) it is one page of text per
/// screen, turned sideways and scrolled down when long; with Scroll it is one continuous
/// column. A reading view only; highlights and notes belong to the pages view, which knows
/// where on the page text sits.
struct PDFTextView: View {
    @Bindable var model: ReaderModel
    let document: PDFDocument
    @Environment(\.palette) private var palette
    @State private var texts: [Int: String] = [:]
    /// Scroll: pages on screen; the first of them is where the pages view will resume.
    @State private var visible: Set<Int> = []
    /// Swipe: the page the pager rests on.
    @State private var pagerPage: Int?

    var body: some View {
        GeometryReader { geometry in
            Group {
                if model.prefs.flow == .paginated { pager } else { column }
            }
            .background(palette.page)
            // The pages view underneath cannot be reached: the text view takes the taps for the edges and the middle.
            .simultaneousGesture(SpatialTapGesture().onEnded { tap in
                model.tapped(x: geometry.size.width > 0 ? Double(tap.location.x / geometry.size.width) : 0.5)
            })
        }
        .accessibilityIdentifier("pdf-text")
    }

    private func pageText(_ index: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Page \(index + 1)").font(Typo.ui(11, weight: .semibold)).foregroundStyle(palette.tertiary)
            Text(texts[index] ?? " ")
                .font(Self.font(model.prefs))
                .lineSpacing(CGFloat(model.prefs.fontSize * (model.prefs.lineSpacing - 1)))
                .foregroundStyle(palette.ink)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task { await load(index) }
    }

    private var inset: CGFloat { CGFloat(model.prefs.margin) + 4 }

    /// Swipe: one page of text per screen, each scrolling on its own when it is long.
    private var pager: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(0..<document.pageCount, id: \.self) { index in
                    ScrollView {
                        pageText(index)
                            .padding(.horizontal, inset)
                            .padding(.top, 28)
                            .padding(.bottom, 24)
                            .frame(maxWidth: 680)
                            .frame(maxWidth: .infinity)
                    }
                    .containerRelativeFrame(.horizontal)
                    .id(index)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $pagerPage)
        .scrollIndicators(.hidden)
        .onAppear { pagerPage = model.textPage }
        .onChange(of: pagerPage) { _, page in
            if let page, page != model.textPage { model.textPage = page }
        }
        .onChange(of: model.textJump) { _, page in
            guard let page else { return }
            model.textJump = nil
            withAnimation(.easeInOut(duration: 0.25)) { pagerPage = page }
        }
    }

    /// Scroll: every page's text in one column.
    private var column: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    ForEach(0..<document.pageCount, id: \.self) { index in
                        pageText(index)
                            .id(index)
                            .onAppear { visible.insert(index); model.textPage = visible.min() ?? index }
                            .onDisappear { visible.remove(index); if let first = visible.min() { model.textPage = first } }
                    }
                }
                .padding(.horizontal, inset)
                .padding(.top, 28)
                .padding(.bottom, 24)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
            .onAppear { proxy.scrollTo(model.textPage, anchor: .top) }
            .onChange(of: model.textJump) { _, page in
                guard let page else { return }
                model.textJump = nil
                proxy.scrollTo(page, anchor: .top)
            }
        }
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
