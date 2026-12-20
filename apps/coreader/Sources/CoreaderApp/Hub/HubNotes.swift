import CoreaderKit
import CoreaderUI
import SwiftUI

/// Capture and the recent notes. A note typed here is kept on this Mac first, so it is
/// never lost to a dropped connection; until Mastisk has it the row says so.
struct HubNotes: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var text = ""
    @State private var isQuick = false
    /// Quick capture waits on Mastisk's model and can take several seconds.
    @State private var isSending = false
    @FocusState private var focused: Bool

    var body: some View {
        let hub = app.hub
        HubPage {
            VStack(alignment: .leading, spacing: 0) {
                Text("Capture").sectionLabel(palette).padding(.bottom, 10)
                capture
                    .padding(.bottom, 40)
                HStack(alignment: .firstTextBaseline) {
                    Text("Recent notes").sectionLabel(palette)
                    Spacer()
                    HubStamp(fetchedAt: hub.notes?.fetchedAt, isOffline: hub.notes?.isOffline ?? false)
                }
                .padding(.bottom, 4)
                Rectangle().fill(palette.rule).frame(height: 0.5)
                if let rows = hub.notes?.value, !rows.isEmpty {
                    ForEach(rows) { row in NoteRow(row: row) }
                } else {
                    Text(hub.hasLooked && !hub.isSyncing ? "No notes yet. Whatever you capture above lands here." : "Loading…")
                        .font(Typo.ui(13)).foregroundStyle(palette.secondary).padding(.vertical, 18)
                }
            }
        }
    }

    private var capture: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $text)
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
                Button {
                    let sent = text, quick = isQuick
                    isSending = true
                    Task {
                        if await app.hub.capture(sent, quick: quick), text == sent { text = "" }
                        isSending = false
                    }
                } label: {
                    HStack(spacing: 6) {
                        if isSending { ProgressView().controlSize(.mini) }
                        Text(isSending ? "Sending" : "Add").font(Typo.ui(13, weight: .medium))
                    }
                    .foregroundStyle(palette.page)
                    .padding(.horizontal, 16).frame(height: 28).background(palette.ink, in: Capsule())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.return, modifiers: .command)
                .help(isQuick ? "Send to Mastisk to be filed (⌘↩)" : "Save this note (⌘↩)")
                .accessibilityLabel(isQuick ? "Add quick capture" : "Add note")
                .disabled(!canSend)
                .opacity(canSend ? 1 : 0.4)
            }
            .padding(.horizontal, 10).padding(.bottom, 10)
        }
        .background(palette.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(focused ? palette.accent.opacity(0.5) : palette.rule, lineWidth: focused ? 1 : 0.5))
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
        .padding(.vertical, 14)
        .overlay(alignment: .bottom) { Rectangle().fill(palette.rule.opacity(0.7)).frame(height: 0.5) }
        .onHover { hovering = $0 }
    }
}
