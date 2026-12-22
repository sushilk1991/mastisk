import CoreaderKit
import CoreaderUI
import SwiftUI

/// Capture and the recent notes. A note typed here is kept on this Mac first, so it is
/// never lost to a dropped connection; until Mastisk has it the row says so.
struct HubNotes: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    private var text: String {
        get { app.hub.noteDraft }
        nonmutating set { app.hub.noteDraft = newValue }
    }
    @State private var isQuick = false
    private var isSending: Bool { app.hub.isSendingNote }
    @FocusState private var focused: Bool

    var body: some View {
        let hub = app.hub
        Page {
            VStack(alignment: .leading, spacing: 24) {
                capture
                CardSection("Recent notes") {
                    if let rows = hub.notes?.value, !rows.isEmpty {
                        ForEach(rows) { NoteRow(row: $0) }
                    } else {
                        Text(hub.hasLooked && !hub.isSyncing ? "No notes yet. Whatever you capture above lands here." : "Loading…")
                            .font(Typo.ui(13.5)).foregroundStyle(palette.secondary)
                    }
                }
            }
        }
    }

    private var capture: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: Bindable(app.hub).noteDraft)
                    .font(Typo.serif(16)).foregroundStyle(palette.ink)
                    .scrollContentBackground(.hidden)
                    .focused($focused)
                    .accessibilityLabel(isQuick ? "Quick capture text" : "Note text")
                    .padding(.horizontal, 10).padding(.vertical, 8)
                if text.isEmpty {
                    Text(isQuick ? "Say it plainly: “remind me to call Sam tomorrow”, “idea: …”. Mastisk decides where it goes." : "A thought, a link, something to remember…")
                        .font(Typo.serif(16)).foregroundStyle(palette.tertiary)
                        .padding(.horizontal, 15).padding(.vertical, 8).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .frame(height: 104)
            HStack(spacing: 10) {
                modeButton("Note", isOn: !isQuick) { isQuick = false }
                modeButton("Quick capture", isOn: isQuick) { isQuick = true }
                Spacer()
                Text("⌘↩").font(Typo.ui(11.5)).foregroundStyle(palette.secondary).accessibilityHidden(true)
                if isSending { ProgressView().controlSize(.small) }
                CapsuleButton(title: isSending ? "Sending" : "Add") {
                    let sent = text, quick = isQuick
                    app.hub.isSendingNote = true
                    Task {
                        if await app.hub.capture(sent, quick: quick), text == sent { text = "" }
                        app.hub.isSendingNote = false
                    }
                }
                .keyboardShortcut(.return, modifiers: .command)
                .help(isQuick ? "Send to Mastisk to be filed (⌘↩)" : "Save this note (⌘↩)")
                .accessibilityLabel(isQuick ? "Add quick capture" : "Add note")
                .disabled(!canSend)
            }
            .padding(.horizontal, 10).padding(.bottom, 10)
        }
        .raisedCard(palette)
        .overlay { if focused { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(palette.accent.opacity(0.5), lineWidth: 1) } }
        // Capture is what this page is for: start typing the moment it opens.
        .onAppear { DispatchQueue.main.async { focused = true } }
        .onChange(of: app.hub.inputFocusRequests) { focused = true }
    }

    private var canSend: Bool { !isSending && app.hub.baseURL != nil && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func modeButton(_ title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(Typo.ui(12, weight: isOn ? .semibold : .regular))
                .foregroundStyle(isOn ? palette.ink : palette.secondary)
                .padding(.horizontal, 10).frame(height: 24)
                .background(isOn ? palette.ink.opacity(0.08) : .clear, in: Capsule())
        }
        .buttonStyle(.plain)
        .help(title == "Note" ? "Save exactly what you type" : "Mastisk reads it and decides where it goes")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct NoteRow: View {
    let row: HubNoteRow
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var hovering = false
    @State private var confirming = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(HubText.plain(app.hub.text(of: row))).font(Typo.ui(14)).foregroundStyle(palette.ink).lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .opacity(row.isPending ? 0.8 : 1)
                HStack(spacing: 8) {
                    if row.isPending {
                        Label("Waiting to send", systemImage: "clock").font(Typo.ui(11.5, weight: .medium)).foregroundStyle(palette.accent)
                    } else if let note = row.note {
                        if let date = note.createdDate { Text(date.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(palette.tertiary) }
                        if let kind = note.classification { Text(kind).foregroundStyle(palette.tertiary) }
                        ForEach(note.tags.prefix(3), id: \.self) { Text("#\($0)").foregroundStyle(palette.tertiary) }
                    }
                }
                .font(Typo.ui(11.5))
            }
            Spacer(minLength: 12)
            if confirming {
                HStack(spacing: 10) {
                    Button("Delete") { if let id = row.note?.id { Task { await app.hub.deleteNote(id) } } }.foregroundStyle(palette.danger)
                        .accessibilityLabel("Confirm delete")
                    Button("Keep") { confirming = false }.foregroundStyle(palette.secondary)
                }
                .buttonStyle(.plain).font(Typo.ui(12, weight: .medium))
            } else if row.note != nil {
                Button { confirming = true } label: {
                    Image(systemName: "trash").font(.system(size: 12)).foregroundStyle(hovering ? palette.ink : palette.tertiary)
                        .frame(width: 26, height: 26).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Delete this note").accessibilityLabel("Delete note: \(HubText.plain(app.hub.text(of: row)).prefix(50))")
            }
        }
        .onHover { hovering = $0 }
    }
}
