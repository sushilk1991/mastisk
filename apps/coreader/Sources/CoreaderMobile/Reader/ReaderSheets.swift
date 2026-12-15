import CoreaderKit
import SwiftUI

struct ReaderSheetView: View {
    @Bindable var model: ReaderModel
    let sheet: ReaderModel.Sheet

    var body: some View {
        switch sheet {
        case .notes: ReaderNotesList(model: model)
        case .contents: ReaderContents(model: model)
        case .appearance: ReaderAppearance(model: model)
        case .newNote: NoteComposer(title: "Note at this place") { text in
            Task { await model.addNote(text) }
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

/// A box to type a note into. Used for a note at the reader's place and in the notebook.
struct NoteComposer: View {
    let title: String
    let onSave: (String) -> Void
    let onClose: () -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            TextEditor(text: $text)
                .focused($focused)
                .padding()
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { Button("Cancel", action: onClose) }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Save") {
                            onSave(text)
                            onClose()
                        }
                        .disabled(CaptureText.cleaned(text) == nil)
                    }
                }
                .onAppear { focused = true }
        }
        // A swipe down must not throw away what was typed; Cancel is the deliberate way out.
        .interactiveDismissDisabled(CaptureText.cleaned(text) != nil)
    }
}
