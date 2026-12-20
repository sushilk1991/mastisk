import CoreaderKit
import CoreaderUI
import SwiftUI
import UIKit

struct NotebookView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var notes: [LibraryNote] = []
    @State private var loaded = false
    @State private var query = NotebookQuery()
    @State private var editing: LibraryNote?
    @State private var composing = false
    @State private var undo: Removed?
    @State private var errorText: String?

    /// A deleted note, kept for a few seconds so Undo can put it back.
    private struct Removed: Identifiable {
        let id = UUID()
        var annotation: Annotation
        var entry: BookEntry
    }

    var body: some View {
        Group {
            if app.needsConnection {
                ConnectPrompt()
            } else {
                list
            }
        }
        .navigationTitle("Notebook")
    }

    private var shown: [LibraryNote] { query.apply(to: notes) }

    /// Notes under their book's name when sorted by book; one flat run otherwise.
    private var groups: [NoteGroup] {
        guard query.sort == .book else { return [NoteGroup(title: nil, notes: shown)] }
        var result: [NoteGroup] = []
        for note in shown {
            if let last = result.last, last.notes.first?.entry.id == note.entry.id {
                result[result.count - 1].notes.append(note)
            } else {
                result.append(NoteGroup(title: note.entry.book.title, notes: [note]))
            }
        }
        return result
    }

    private struct NoteGroup: Identifiable {
        var title: String?
        var notes: [LibraryNote]
        var id: String { notes.first?.id ?? "empty" }
    }

    private var list: some View {
        List {
            ForEach(groups) { group in
                Section {
                    ForEach(group.notes) { note in
                        // A tap opens the book at this passage; everything else is on the long press or a swipe.
                        Button { open(note) } label: { NotebookRow(note: note, showsBook: group.title == nil) }
                            .accessibilityIdentifier("notebook-row")
                            .accessibilityHint("Opens the book at this passage")
                            .contextMenu {
                                // The note's own text sits in a row that opens the book, so its links are here.
                                ForEach(MarkdownBlocks.pageLinks(in: note.annotation.note)) { page in
                                    Button { app.open(.article(ArticleRoute(id: page.id, title: page.title))) } label: {
                                        Label("Open \(page.title)", systemImage: "doc.text")
                                    }
                                }
                                Button { editing = note } label: { Label("Edit Note", systemImage: "square.and.pencil") }
                                Button { copy(note) } label: { Label("Copy", systemImage: "doc.on.doc") }
                                Button(role: .destructive) { Task { await remove(note) } } label: { Label("Delete", systemImage: "trash") }
                            }
                            .swipeActions(edge: .trailing) {
                                Button("Delete", role: .destructive) { Task { await remove(note) } }
                            }
                            .swipeActions(edge: .leading) {
                                Button("Edit") { editing = note }.tint(palette.accent)
                            }
                    }
                } header: {
                    if let title = group.title { Text(title) }
                }
            }
            if shown.isEmpty { emptyRow }
        }
        .listStyle(.insetGrouped)
        .pageBackground(palette)
        .searchable(text: $query.text, prompt: "Search highlights and notes")
        .refreshable { await load() }
        .task(id: app.libraryTick) { await load() }
        .toolbar { toolbar }
        .sheet(item: $editing) { note in
            NotebookNoteEditor(note: note, onChange: { updated in replace(updated) }, onOpen: { open(note) })
                .environment(\.palette, palette)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $composing) {
            NotebookComposer { await load() }
                .environment(\.palette, palette)
                .presentationDetents([.medium, .large])
        }
        .safeAreaInset(edge: .bottom) { undoBar }
        .alert("Could not change the notes", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorText ?? "")
        }
    }

    @ViewBuilder
    private var emptyRow: some View {
        if !loaded {
            ProgressView().frame(maxWidth: .infinity)
        } else if query.isFiltering {
            Text("Nothing matches.").foregroundStyle(palette.secondary)
        } else {
            Text("Highlights and notes from every book show up here.").foregroundStyle(palette.secondary)
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Menu {
                Picker("Show", selection: $query.kind) {
                    Text("Everything").tag(NotebookQuery.Kind?.none)
                    Text("Highlights").tag(NotebookQuery.Kind?.some(.highlights))
                    Text("With a note").tag(NotebookQuery.Kind?.some(.notes))
                }
                Picker("Book", selection: $query.bookID) {
                    Text("All books").tag(String?.none)
                    ForEach(NotebookQuery.books(in: notes), id: \.entry.id) { item in
                        Text("\(item.entry.book.title) (\(item.count))").tag(String?.some(item.entry.id))
                    }
                }
                Picker("Order", selection: $query.sort) {
                    Text("By book").tag(NotebookQuery.Sort.book)
                    Text("Newest").tag(NotebookQuery.Sort.newest)
                    Text("Oldest").tag(NotebookQuery.Sort.oldest)
                }
            } label: {
                Label("Filter", systemImage: query.isFiltering ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
            }
            .accessibilityValue(query.isFiltering ? "Filtered" : "")
            .accessibilityIdentifier("notebook-filter")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button { composing = true } label: { Label("New note", systemImage: "square.and.pencil") }
                .disabled(app.books.isEmpty)
                .accessibilityIdentifier("notebook-compose")
        }
    }

    @ViewBuilder
    private var undoBar: some View {
        if let undo {
            HStack {
                Text("Note deleted").font(Typo.ui(14)).foregroundStyle(palette.ink)
                Spacer()
                Button("Undo") { Task { await restore(undo) } }.font(Typo.ui(14, weight: .semibold)).tapTarget()
            }
            .padding(14)
            .background(palette.raised, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(palette.rule, lineWidth: 0.5))
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .task(id: undo.id) {
                try? await Task.sleep(for: .seconds(7))
                if !Task.isCancelled { withAnimation { self.undo = nil } }
            }
        }
    }

    // MARK: Actions

    private func load() async {
        guard let writer = app.writer else { return }
        if let all = try? await writer.allNotes() { notes = all }
        loaded = true
    }

    private func open(_ note: LibraryNote) {
        editing = nil
        app.open(note.entry, link: .annotation(bookID: note.entry.id, annotationID: note.annotation.id))
    }

    /// The passage and the note as plain text.
    private func copy(_ note: LibraryNote) {
        let text = [note.annotation.quote, note.annotation.note].filter { !$0.isEmpty }.joined(separator: "\n\n")
        UIPasteboard.general.string = text
    }

    private func replace(_ updated: LibraryNote) {
        if let index = notes.firstIndex(where: { $0.id == updated.id }) { notes[index] = updated }
    }

    private func remove(_ note: LibraryNote) async {
        guard let writer = app.writer else { return }
        do {
            // What the file held at that moment is what Undo puts back.
            guard let removed = try await writer.remove(note.annotation.id, from: note.entry) else {
                notes.removeAll { $0.id == note.id }
                return
            }
            notes.removeAll { $0.id == note.id }
            withAnimation { undo = Removed(annotation: removed, entry: note.entry) }
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func restore(_ removed: Removed) async {
        guard let writer = app.writer else { return }
        do {
            try await writer.restore(removed.annotation, in: removed.entry)
            withAnimation { undo = nil }
            await load()
        } catch {
            errorText = error.localizedDescription
        }
    }
}

private struct NotebookRow: View {
    let note: LibraryNote
    let showsBook: Bool
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                AnnotationRow(annotation: note.annotation)
                if showsBook {
                    Text(note.entry.book.title).font(Typo.ui(12, weight: .semibold)).foregroundStyle(palette.tertiary).lines(1)
                }
            }
            // The chevron says the row opens something; an "Open in book" line under every
            // row only repeated it. VoiceOver hears it as a hint instead.
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(palette.tertiary).accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .accessibilityHint("Opens the book at this passage")
    }
}

private struct NotebookNoteEditor: View {
    let note: LibraryNote
    let onChange: (LibraryNote) -> Void
    let onOpen: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var text: String
    @State private var current: LibraryNote
    @State private var errorText: String?

    init(note: LibraryNote, onChange: @escaping (LibraryNote) -> Void, onOpen: @escaping () -> Void) {
        self.note = note
        self.onChange = onChange
        self.onOpen = onOpen
        _text = State(initialValue: note.annotation.note)
        _current = State(initialValue: note)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if !current.annotation.quote.isEmpty {
                        Text(current.annotation.quote).font(Typo.serif(16, italic: true))
                    }
                    Text(current.entry.book.title).font(Typo.ui(12)).foregroundStyle(palette.tertiary)
                }
                Section("Note") { TextEditor(text: $text).frame(minHeight: 120) }
                if current.annotation.kind == .highlight {
                    Section("Colour") {
                        HStack(spacing: 4) {
                            ForEach(HighlightColor.allCases, id: \.self) { color in
                                HighlightDot(color: color, selected: current.annotation.color == color) {
                                    Task { await apply(.color(color)) }
                                }
                            }
                        }
                    }
                }
                Section { Button("Open in book", action: onOpen) }
                if let errorText { Section { Text(errorText).foregroundStyle(palette.danger) } }
            }
            .navigationTitle("Note")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        Task {
                            if text != current.annotation.note { await apply(.note(text)) }
                            if errorText == nil { dismiss() }
                        }
                    }
                }
            }
            // A swipe down must not throw away an edited note: Done saves it, Cancel drops it.
            .interactiveDismissDisabled(text != current.annotation.note)
        }
    }

    private func apply(_ change: AnnotationChange) async {
        guard let writer = app.writer else { return }
        do {
            if let updated = try await writer.change(current.annotation.id, in: current.entry, change) {
                current.annotation = updated
                onChange(current)
                errorText = nil
            } else {
                errorText = "This note was removed on another device."
            }
        } catch {
            errorText = error.localizedDescription
        }
    }
}

/// A free-standing note: pick the book, type the note.
private struct NotebookComposer: View {
    let onSaved: () async -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var bookID = ""
    @State private var text = ""
    @State private var errorText: String?

    private var sortedBooks: [BookEntry] {
        app.books.sorted { ($0.book.lastOpenedAt ?? .distantPast) > ($1.book.lastOpenedAt ?? .distantPast) }
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("Book", selection: $bookID) {
                    ForEach(sortedBooks) { Text($0.book.title).tag($0.id) }
                }
                Section("Note") { TextEditor(text: $text).frame(minHeight: 140) }
                if let errorText { Text(errorText).foregroundStyle(palette.danger) }
            }
            .navigationTitle("New note")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Save") { Task { await save() } }
                        .disabled(CaptureText.cleaned(text) == nil || bookID.isEmpty)
                }
            }
            .onAppear { if bookID.isEmpty { bookID = sortedBooks.first?.id ?? "" } }
        }
    }

    private func save() async {
        guard let writer = app.writer, let entry = app.entry(id: bookID), let text = CaptureText.cleaned(text) else { return }
        do {
            try await writer.addNote(text, to: entry)
            await onSaved()
            dismiss()
        } catch {
            errorText = error.localizedDescription
        }
    }
}
