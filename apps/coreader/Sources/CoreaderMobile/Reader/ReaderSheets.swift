import CoreaderKit
import CoreaderUI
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
                    Text(annotation.note).font(Typo.ui(14)).foregroundStyle(palette.ink).lines(4)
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

    var body: some View {
        NavigationStack {
            List(model.toc) { item in
                Button { model.go(to: item) } label: {
                    Text(item.label.isEmpty ? "Untitled" : item.label)
                        .padding(.leading, CGFloat(min(item.depth, 4)) * 14)
                }
            }
            .listStyle(.plain)
            .navigationTitle("Contents")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { model.sheet = nil } } }
        }
    }
}

private struct ReaderAppearance: View {
    @Bindable var model: ReaderModel

    var body: some View {
        NavigationStack {
            Form {
                Picker("Theme", selection: $model.prefs.theme) {
                    ForEach(ReaderTheme.allCases) { Text($0.title).tag($0) }
                }
                Stepper(value: $model.prefs.fontSize, in: 13...30, step: 1) {
                    Text("Text size \(Int(model.prefs.fontSize))")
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
