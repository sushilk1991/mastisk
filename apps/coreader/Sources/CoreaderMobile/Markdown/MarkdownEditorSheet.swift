import CoreaderKit
import CoreaderUI
import SwiftUI

/// What an edit sheet needs to say when it cannot save.
enum EditFailure: Error {
    /// The text on Mastisk changed after this editor opened it.
    case changedElsewhere
    case failed(String)

    init(_ error: Error) {
        if case HubError.http(let status, _) = error, status == 409 { self = .changedElsewhere } else { self = .failed(HubErrorText.message(for: error)) }
    }
}

/// A basic editor for an article or a note: an optional title and the Markdown body, with a
/// Preview switch (drawn by the same renderer as reading), Save and Cancel. `save` throws an
/// `EditFailure`; a conflict offers to keep editing or to drop the edit and reload.
struct MarkdownEditorSheet: View {
    let heading: String
    let showsTitle: Bool
    let initialTitle: String
    let initialBody: String
    let save: (_ title: String, _ body: String) async throws -> Void
    /// Called after a conflict when the person chooses to drop their edit and reload.
    let reload: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var title: String
    @State private var text: String
    @State private var previewing = false
    @State private var saving = false
    @State private var problem: String?
    @State private var conflict = false
    @State private var confirmingDiscard = false
    @FocusState private var focused: Bool

    init(heading: String, showsTitle: Bool, title: String, body: String,
         save: @escaping (String, String) async throws -> Void, reload: @escaping () -> Void) {
        self.heading = heading
        self.showsTitle = showsTitle
        initialTitle = title
        initialBody = body
        self.save = save
        self.reload = reload
        _title = State(initialValue: title)
        _text = State(initialValue: body)
    }

    private var dirty: Bool { title != initialTitle || text != initialBody }
    private var canSave: Bool { dirty && !saving && !(showsTitle && title.trimmingCharacters(in: .whitespaces).isEmpty) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Mode", selection: $previewing) {
                    Text("Edit").tag(false)
                    Text("Preview").tag(true)
                }
                .pickerStyle(.segmented)
                .padding([.horizontal, .top], 16)
                .padding(.bottom, 8)
                .accessibilityIdentifier("editor-mode")
                if let problem {
                    Text(problem).font(Typo.ui(13)).foregroundStyle(palette.danger).padding(.horizontal, 16).padding(.bottom, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if previewing { preview } else { editor }
            }
            .background(palette.page)
            .navigationTitle(heading)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { if dirty { confirmingDiscard = true } else { dismiss() } }
                        .accessibilityIdentifier("editor-cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button { Task { await commit() } } label: {
                        if saving { ProgressView() } else { Text("Save").bold() }
                    }
                    .disabled(!canSave)
                    .accessibilityIdentifier("editor-save")
                }
            }
            .confirmationDialog("Discard your changes?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
                Button("Discard changes", role: .destructive) { dismiss() }
                Button("Keep editing", role: .cancel) {}
            }
            .alert("Changed somewhere else", isPresented: $conflict) {
                Button("Keep editing", role: .cancel) {}
                Button("Discard mine and reload", role: .destructive) { dismiss(); reload() }
            } message: {
                Text("This was edited on another device or in the web app since you opened it. Saving now would overwrite that. Copy your text if you want to keep it, then reload.")
            }
        }
        .interactiveDismissDisabled(dirty)
    }

    private var editor: some View {
        VStack(spacing: 0) {
            if showsTitle {
                TextField("Title", text: $title, axis: .vertical)
                    .font(Typo.display(20, weight: .semibold)).foregroundStyle(palette.ink)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .accessibilityIdentifier("editor-title")
                Divider()
            }
            TextEditor(text: $text)
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(palette.ink)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 12)
                .focused($focused)
                .autocorrectionDisabled()
                .accessibilityLabel("Markdown")
                .accessibilityIdentifier("editor-body")
        }
    }

    private var preview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if showsTitle { Text(title).font(Typo.display(26, weight: .semibold)).foregroundStyle(palette.ink) }
                MarkdownView(markdown: text, followsLinks: false)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
    }

    private func commit() async {
        saving = true
        problem = nil
        defer { saving = false }
        do {
            try await save(title, text)
            dismiss()
        } catch let failure as EditFailure {
            switch failure {
            case .changedElsewhere: conflict = true
            case .failed(let message): problem = message
            }
        } catch {
            problem = HubErrorText.message(for: error)
        }
    }
}
