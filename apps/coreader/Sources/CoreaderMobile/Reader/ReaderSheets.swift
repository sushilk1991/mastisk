import CoreaderKit
import CoreaderUI
import PDFKit
import SwiftUI

struct ReaderSheetView: View {
    @Bindable var model: ReaderModel
    let sheet: ReaderModel.Sheet

    var body: some View {
        switch sheet {
        case .notes: ReaderNotesList(model: model)
        case .contents: ReaderContents(model: model)
        case .appearance: ReaderAppearance(model: model)
        case .newNote:
            NoteComposer(place: model.noteDraft?.place ?? "", excerpt: model.noteDraft?.selection?.text) { text in
                Task { await model.saveNote(text) }
            } onClose: { model.sheet = nil }
        case .annotation(let id): AnnotationEditor(model: model, id: id)
        }
    }
}

private struct ReaderNotesList: View {
    @Bindable var model: ReaderModel
    @Environment(\.palette) private var palette

    var body: some View {
        NavigationStack {
            Group {
                if model.annotations.isEmpty {
                    ContentUnavailableView("No notes yet", systemImage: "highlighter",
                                           description: Text("Select text in the book to highlight it, or add a note from the menu."))
                } else {
                    List(model.annotations) { annotation in
                        Button { model.go(to: annotation) } label: { AnnotationRow(annotation: annotation) }
                            .accessibilityIdentifier("annotation-row")
                            .swipeActions {
                                Button("Edit") { model.sheet = .annotation(annotation.id) }.tint(palette.accent)
                            }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("Notes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { model.sheet = nil } } }
        }
    }
}

struct AnnotationRow: View {
    let annotation: Annotation
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if annotation.kind == .highlight {
                RoundedRectangle(cornerRadius: 2).fill(annotation.color.color).frame(width: 4)
            }
            VStack(alignment: .leading, spacing: 4) {
                if !annotation.quote.isEmpty {
                    Text(annotation.quote).font(Typo.serif(15, italic: true)).foregroundStyle(palette.ink).lines(4)
                }
                if !annotation.note.isEmpty {
                    // Notes are Markdown: *emphasis* shows as italics, not asterisks.
                    Text((try? AttributedString(markdown: annotation.note, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(annotation.note))
                        .font(Typo.ui(14)).foregroundStyle(palette.ink).lines(4)
                }
                if let label = annotation.locator.label ?? annotation.chapter {
                    Text(label).font(Typo.ui(11)).foregroundStyle(palette.tertiary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ReaderContents: View {
    @Bindable var model: ReaderModel
    @Environment(\.palette) private var palette
    @State private var pdfTab = PDFTab.outline

    enum PDFTab: String, CaseIterable, Identifiable {
        case outline = "Outline", pages = "Pages"
        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack {
            Group {
                if model.isPDF { pdfBody } else { epubBody }
            }
            .navigationTitle(model.isPDF ? "Pages" : "Contents")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { model.sheet = nil } } }
        }
        .accessibilityIdentifier("reader-contents")
    }

    private var epubBody: some View {
        ScrollViewReader { proxy in
            List(model.toc) { item in
                let here = !model.chapter.isEmpty && item.label.trimmingCharacters(in: .whitespaces) == model.chapter
                Button { model.go(to: item) } label: {
                    HStack {
                        Text(item.label.isEmpty ? "Untitled" : item.label)
                            .font(item.depth == 0 ? Typo.ui(16, weight: .semibold) : Typo.ui(15))
                            .foregroundStyle(item.depth == 0 ? palette.ink : palette.secondary)
                            .padding(.leading, CGFloat(min(item.depth, 4)) * 16)
                        Spacer()
                        if here { Image(systemName: "bookmark.fill").foregroundStyle(palette.accent).accessibilityLabel("Current chapter") }
                    }
                }
                .id(item.id)
                .accessibilityIdentifier("toc-row")
            }
            .listStyle(.plain)
            .onAppear {
                if let current = model.toc.first(where: { $0.label.trimmingCharacters(in: .whitespaces) == model.chapter }) {
                    proxy.scrollTo(current.id, anchor: .center)
                }
            }
        }
    }

    private var pdfBody: some View {
        VStack(spacing: 0) {
            Picker("Show", selection: $pdfTab) {
                ForEach(PDFTab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16).padding(.vertical, 8)
            if pdfTab == .outline && !model.outline.isEmpty {
                List(model.outline) { item in
                    Button { model.go(toPage: item.page) } label: {
                        HStack {
                            Text(item.label).font(item.depth == 0 ? Typo.ui(16, weight: .semibold) : Typo.ui(15))
                                .foregroundStyle(item.depth == 0 ? palette.ink : palette.secondary)
                                .padding(.leading, CGFloat(min(item.depth, 4)) * 16)
                            Spacer()
                            Text("\(item.page + 1)").font(Typo.ui(13)).foregroundStyle(palette.tertiary)
                        }
                    }
                    .accessibilityIdentifier("outline-row")
                }
                .listStyle(.plain)
            } else {
                if pdfTab == .outline {
                    Text("This PDF has no outline. Browse its pages instead.")
                        .font(Typo.ui(14)).foregroundStyle(palette.secondary).padding(.horizontal, 16).padding(.top, 4)
                }
                PDFThumbnails(model: model)
            }
        }
    }
}

/// Every page as a small picture; tap to go there. Thumbnails render as they scroll in.
private struct PDFThumbnails: View {
    @Bindable var model: ReaderModel
    @Environment(\.palette) private var palette

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 12)], spacing: 14) {
                    ForEach(0..<model.pageCount, id: \.self) { index in
                        Button { model.go(toPage: index) } label: {
                            VStack(spacing: 4) {
                                PDFThumbnail(document: model.pdf?.document, index: index)
                                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(index == model.currentPage ? palette.accent : palette.rule, lineWidth: index == model.currentPage ? 2 : 0.5))
                                Text("\(index + 1)").font(Typo.ui(12)).foregroundStyle(index == model.currentPage ? palette.accent : palette.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .id(index)
                        .accessibilityLabel("Page \(index + 1)")
                    }
                }
                .padding(16)
            }
            .onAppear { proxy.scrollTo(model.currentPage, anchor: .center) }
        }
        .accessibilityIdentifier("pdf-thumbnails")
    }
}

private struct PDFThumbnail: View {
    let document: PDFDocument?
    let index: Int
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Rectangle().fill(.quaternary).aspectRatio(0.77, contentMode: .fit)
            }
        }
        .task {
            guard image == nil, let page = document?.page(at: index) else { return }
            image = page.thumbnail(of: CGSize(width: 200, height: 260), for: .cropBox)
        }
    }
}

private struct ReaderAppearance: View {
    @Bindable var model: ReaderModel
    @Environment(\.palette) private var palette

    /// One setting for every format: swipe a page at a time, or scroll.
    private var pageTurn: some View {
        Picker("Page turn", selection: $model.prefs.flow) {
            ForEach(ReaderPrefs.Flow.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("reader-flow")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Theme") {
                    HStack(spacing: 10) {
                        ForEach(ReaderTheme.allCases) { theme in
                            let p = theme.resolved(model.scheme).palette
                            Button { model.prefs.theme = theme } label: {
                                VStack(spacing: 6) {
                                    Text("Aa").font(Typo.display(18)).foregroundStyle(p.ink)
                                        .frame(maxWidth: .infinity, minHeight: 44)
                                        .background(p.page, in: RoundedRectangle(cornerRadius: 10))
                                        .overlay(RoundedRectangle(cornerRadius: 10)
                                            .stroke(model.prefs.theme == theme ? palette.accent : palette.rule, lineWidth: model.prefs.theme == theme ? 2.5 : 0.5))
                                    Text(theme.title).font(Typo.ui(11)).foregroundStyle(palette.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(theme.title) theme")
                            .accessibilityAddTraits(model.prefs.theme == theme ? .isSelected : [])
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
                }
                Section {
                    pageTurn
                } header: {
                    Text("Page turn")
                } footer: {
                    Text(model.prefs.flow == .paginated ? "Swipe sideways to turn the page, or tap the left or right edge." : "Scroll up and down; pages run together.")
                }
                if !model.isPDF {
                    Section("Text") {
                        Picker("Font", selection: $model.prefs.face) {
                            ForEach(ReaderPrefs.Face.allCases) { Text($0.title).tag($0) }
                        }
                        .accessibilityIdentifier("reader-font")
                        HStack(spacing: 12) {
                            Image(systemName: "textformat.size.smaller").accessibilityHidden(true)
                            Slider(value: $model.prefs.fontSize, in: 13...32, step: 1)
                                .accessibilityLabel("Text size").accessibilityValue("\(Int(model.prefs.fontSize))")
                                .accessibilityIdentifier("reader-size")
                            Image(systemName: "textformat.size.larger").accessibilityHidden(true)
                        }
                        HStack(spacing: 12) {
                            Image(systemName: "text.justify.leading").accessibilityHidden(true)
                            Slider(value: $model.prefs.lineSpacing, in: 1.2...2.0, step: 0.05)
                                .accessibilityLabel("Line spacing")
                            Image(systemName: "line.3.horizontal").accessibilityHidden(true)
                        }
                        HStack(spacing: 12) {
                            Image(systemName: "rectangle.portrait.arrowtriangle.2.inward").accessibilityHidden(true)
                            Slider(value: $model.prefs.margin, in: 8...64, step: 4)
                                .accessibilityLabel("Margins")
                            Image(systemName: "rectangle.portrait").accessibilityHidden(true)
                        }
                        Toggle("Justify text", isOn: $model.prefs.justify)
                    }
                } else {
                    Section {
                        Toggle("Trim page margins", isOn: $model.prefs.trimsPDFMargins)
                            .accessibilityIdentifier("reader-trim")
                        Toggle("Reflow as text", isOn: Binding(get: { model.textMode }, set: { _ in model.toggleTextMode() }))
                        Stepper(value: $model.prefs.fontSize, in: 13...32, step: 1) { Text("Text size \(Int(model.prefs.fontSize))") }
                            .disabled(!model.textMode)
                    } footer: {
                        Text("Trimming crops each page to its text, so print fills the width. Text mode shows the page text in the reading typeface; highlighting works on the pages view.")
                    }
                }
            }
            .navigationTitle("Appearance")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { model.sheet = nil } } }
        }
    }
}

private struct AnnotationEditor: View {
    @Bindable var model: ReaderModel
    let id: String
    @State private var text = ""
    @State private var loaded = false
    @State private var confirmingDelete = false
    @Environment(\.palette) private var palette

    private var annotation: Annotation? { model.annotations.first { $0.id == id } }

    var body: some View {
        NavigationStack {
            Form {
                if let annotation {
                    if !annotation.quote.isEmpty {
                        Section { Text(annotation.quote).font(Typo.serif(16, italic: true)) }
                    }
                    Section("Note") {
                        TextEditor(text: $text).frame(minHeight: 120)
                    }
                    if annotation.kind == .highlight {
                        Section("Colour") {
                            HStack(spacing: 4) {
                                ForEach(HighlightColor.allCases, id: \.self) { color in
                                    HighlightDot(color: color, selected: annotation.color == color) {
                                        Task { await model.edit(id, .color(color)) }
                                    }
                                }
                            }
                        }
                    }
                    Section {
                        Button("Delete", role: .destructive) { confirmingDelete = true }
                    }
                } else {
                    Text("This note is gone.")
                }
            }
            .navigationTitle("Highlight")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Cancel") { model.sheet = nil } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        Task {
                            if let annotation, text != annotation.note { await model.edit(id, .note(text)) }
                            model.sheet = nil
                        }
                    }
                }
            }
            // A swipe down must not throw away an edited note: Done saves it, Cancel drops it.
            .interactiveDismissDisabled(loaded && annotation != nil && text != (annotation?.note ?? ""))
            .confirmationDialog("Delete this highlight and its note?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    Task {
                        await model.delete(id)
                        model.sheet = nil
                    }
                }
            }
            .onAppear {
                guard !loaded else { return }
                loaded = true
                text = annotation?.note ?? ""
            }
        }
    }
}

/// Write a note at the reader's place. Says where it will sit (chapter and page) and, when
/// text is selected, quotes it. Cancel writes nothing.
struct NoteComposer: View {
    let place: String
    let excerpt: String?
    let onSave: (String) -> Void
    let onClose: () -> Void
    @State private var text = ""
    @FocusState private var focused: Bool
    @Environment(\.palette) private var palette

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                context
                TextEditor(text: $text)
                    .focused($focused)
                    .scrollContentBackground(.hidden)
                    .font(Typo.ui(17))
                    .padding(.horizontal, -5)
                    .overlay(alignment: .topLeading) {
                        if text.isEmpty {
                            Text("Write a note").font(Typo.ui(17)).foregroundStyle(palette.tertiary)
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .navigationTitle("New Note")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Cancel", action: onClose) }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Save") {
                        onSave(text)
                        onClose()
                    }
                    .fontWeight(.semibold)
                    .disabled(CaptureText.cleaned(text) == nil)
                }
            }
            .onAppear { focused = true }
        }
        // A swipe down must not throw away what was typed; Cancel is the deliberate way out.
        .interactiveDismissDisabled(CaptureText.cleaned(text) != nil)
        // Opaque: the default glass let the page's text show through what is being typed.
        .presentationBackground(palette.page)
    }

    private var context: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let excerpt, !excerpt.isEmpty {
                HStack(alignment: .top, spacing: 10) {
                    RoundedRectangle(cornerRadius: 1.5).fill(palette.accent).frame(width: 3)
                    Text(excerpt).font(Typo.serif(15, italic: true)).foregroundStyle(palette.secondary).lines(3)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            if !place.isEmpty {
                Label(place, systemImage: "bookmark").font(Typo.ui(13)).foregroundStyle(palette.tertiary).lines(1)
            }
        }
    }
}
