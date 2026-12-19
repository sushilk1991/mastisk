import CoreaderKit
import CoreaderUI
import SwiftUI

/// A thought, sent to Mastisk as a note or a quick capture. When Mastisk cannot be reached
/// it is saved on the phone and goes out at the next sync.
struct CaptureView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var text = ""
    @State private var mode: CaptureMode = .quick
    @State private var isSending = false
    @State private var result: (text: String, isProblem: Bool)?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Picker("Kind", selection: $mode) {
                    ForEach(CaptureMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                TextEditor(text: $text)
                    .accessibilityIdentifier("capture-text")
                    .accessibilityLabel(mode == .note ? "Note text" : "Quick capture text")
                    .focused($focused)
                    .padding(8)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 10))
                Text(mode == .quick ? "Mastisk decides what it is: a task, a journal line or a note." : "Saved as a note for Mastisk to file.")
                    .font(Typo.ui(12)).foregroundStyle(palette.secondary)
                if let result {
                    Text(result.text).font(Typo.ui(13)).foregroundStyle(result.isProblem ? palette.danger : palette.secondary)
                }
            }
            .padding(16)
            .navigationTitle("Capture")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Cancel") { dismiss() }.accessibilityIdentifier("capture-cancel") }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await send() }
                    } label: {
                        if isSending { ProgressView() } else { Text("Save") }
                    }
                    .accessibilityLabel(isSending ? "Saving" : "Save")
                    .accessibilityIdentifier("capture-save")
                    .disabled(CaptureText.cleaned(text) == nil || isSending)
                }
            }
            .toolbar {
                // The keyboard has no way to close it on a phone when the field takes returns.
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { focused = false }.accessibilityIdentifier("keyboard-done")
                }
            }
            .onAppear { focused = true }
        }
        // A swipe down must not throw away what was typed; Cancel is the deliberate way out.
        .interactiveDismissDisabled(CaptureText.cleaned(text) != nil)
    }

    private func send() async {
        guard let hub = app.hub, let cleaned = CaptureText.cleaned(text) else { return }
        isSending = true
        defer { isSending = false }
        do {
            let outcome = mode == .note ? try await hub.addNote(cleaned) : try await hub.quickCapture(cleaned)
            let message = CaptureText.message(for: outcome)
            result = message
            await app.screens?.showCurrent()
            await app.refreshStatus()
            if !message.isProblem {
                try? await Task.sleep(for: .milliseconds(600))
                dismiss()
            }
        } catch {
            // The queue could not be written: nothing was saved, so say so and keep the text.
            result = ("Could not save this on the phone: \(error.localizedDescription)", true)
        }
    }
}

/// What is waiting for Mastisk, what it refused, and the means to act on both. The wording
/// comes from `SyncExplainer`, which only states what is known.
struct SyncView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var rows: [SyncRow] = []
    @State private var loaded = false
    @State private var errorText: String?
    /// The change the person asked to discard, until they confirm or keep it.
    @State private var confirming: SyncRow?

    private var explanation: SyncExplanation {
        let status = app.hubStatus
        return SyncExplainer.explain(
            isReachable: status?.isReachable,
            pending: status?.pendingCount ?? rows.filter { !$0.isFailed }.count,
            failed: status?.failedCount ?? rows.filter(\.isFailed).count,
            lastContact: status?.lastSync,
            lastAttempt: app.lastHubAttempt,
            address: app.hubAddress.address.map { SyncExplainer.display(address: $0.url) },
            now: Date())
    }

    var body: some View {
        NavigationStack {
            List {
                statusSection(explanation)
                Section("Changes") {
                    if rows.isEmpty {
                        Text(loaded ? "Nothing is waiting on this phone." : "Loading…")
                            .foregroundStyle(palette.secondary)
                            .accessibilityIdentifier("sync-empty")
                    }
                    ForEach(rows) { row in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(row.title).font(Typo.ui(15, weight: .semibold)).foregroundStyle(palette.ink)
                                .accessibilityIdentifier("sync-row-title")
                            Text(row.detail).font(Typo.ui(12)).foregroundStyle(row.isFailed ? palette.danger : palette.secondary)
                                .accessibilityIdentifier("sync-row-detail")
                            // A refused change can be retried or dropped; one still waiting can be
                            // dropped too (that is how a note that never left the phone is taken back).
                            HStack(spacing: 12) {
                                if row.isFailed {
                                    Button("Retry") { Task { await act(sendNow: true) { try await $0.retry(operationID: row.id) } } }
                                        .accessibilityIdentifier("sync-retry")
                                }
                                Button("Discard", role: .destructive) { confirming = row }
                                    .accessibilityIdentifier("sync-discard")
                            }
                            .buttonStyle(.bordered)
                            .font(Typo.ui(13))
                        }
                        // Identifiers sit on the children, one title per row: an identifier on
                        // the container would be copied onto every child and inflate counts.
                        .accessibilityElement(children: .contain)
                    }
                }
                if let errorText { Section { Text(errorText).foregroundStyle(palette.danger) } }
            }
            .accessibilityIdentifier("sync-list")
            .pageBackground(palette)
            // An alert, not a dialog: both choices are always on screen, and Keep is explicit.
            .alert("Discard this change?", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                   presenting: confirming) { row in
                Button("Discard", role: .destructive) {
                    Task { await act(sendNow: false) { try await $0.discard(operationID: row.id) } }
                }
                .accessibilityIdentifier("sync-discard-confirm")
                Button("Keep", role: .cancel) {}
                    .accessibilityIdentifier("sync-discard-keep")
            } message: { row in
                Text(row.isFailed ? "Mastisk refused it. It cannot be brought back."
                                  : "It has not been sent to Mastisk and cannot be brought back.")
            }
            .navigationTitle("Sync")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() }.accessibilityIdentifier("sync-done") } }
            .task { await keepCurrent() }
        }
    }

    @ViewBuilder
    private func statusSection(_ explanation: SyncExplanation) -> some View {
        Section {
            Label {
                Text(explanation.headline).font(Typo.ui(16, weight: .semibold)).foregroundStyle(palette.ink)
            } icon: {
                Image(systemName: icon(explanation.state)).foregroundStyle(explanation.state == .reachable ? palette.positive : palette.secondary)
            }
            .accessibilityIdentifier("sync-headline")
            ForEach(Array(explanation.lines.enumerated()), id: \.offset) { _, line in
                Text(line).font(Typo.ui(14)).foregroundStyle(palette.secondary)
                    .accessibilityIdentifier("sync-line")
            }
            if !explanation.troubleshooting.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("If it keeps failing, check that").font(Typo.ui(14, weight: .semibold)).foregroundStyle(palette.ink)
                    ForEach(explanation.troubleshooting, id: \.self) { step in
                        Text("• \(step)").font(Typo.ui(14)).foregroundStyle(palette.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("sync-troubleshooting")
            }
            if explanation.offersSettings {
                Button("Open Settings") {
                    dismiss()
                    app.section = .settings
                }
                .accessibilityIdentifier("sync-open-settings")
            }
            Button {
                Task {
                    await app.sync()
                    await load()
                }
            } label: {
                HStack { Text("Sync now"); Spacer(); if app.isSyncing { ProgressView() } }
            }
            .disabled(app.isSyncing)
            .accessibilityIdentifier("sync-now")
        }
    }

    private func icon(_ state: SyncExplanation.State) -> String {
        switch state {
        case .reachable: "checkmark.circle"
        case .unreachable: "wifi.slash"
        case .neverTried: "questionmark.circle"
        }
    }

    /// The list is read from the queue, so it is read again whenever the queue changes
    /// (a write made while the sheet is open, a sync finishing in the background), and the
    /// status above it is refreshed on the same beat.
    private func keepCurrent() async {
        var seen: SyncKey?
        while !Task.isCancelled {
            if let hub = app.hub {
                let key = SyncKey(pending: await hub.pendingOperations().map { "\($0.id)#\($0.attempts)" }, failed: await hub.failedOperations().map(\.id))
                if key != seen { seen = key; await load() } else { await app.refreshStatus() }
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    private struct SyncKey: Equatable { var pending: [String]; var failed: [String] }

    private func load() async {
        guard let hub = app.hub else { return }
        rows = SyncRows.rows(pending: await hub.pendingOperations(), failed: await hub.failedOperations(), now: Date())
        loaded = true
        await app.refreshStatus()
    }

    private func act(sendNow: Bool, _ work: (HubStore) async throws -> Void) async {
        guard let hub = app.hub else { return }
        do {
            try await work(hub)
            errorText = nil
            // A retried change goes out now, not at the next sync.
            if sendNow { await hub.syncNow() }
        } catch {
            errorText = error.localizedDescription
        }
        await load()
        await app.screens?.showCurrent()
    }
}
