import CoreaderKit
import CoreaderUI
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var editing = false

    var body: some View {
        Form {
            librarySection
        }
        .pageBackground(palette)
        .navigationTitle("Settings")
        // Inline like every page pushed from More: a large title under More's inline bar
        // drew over the first section header.
        .navigationBarTitleDisplayMode(.inline)
        .task { await app.refreshPending() }
        .sheet(isPresented: $editing) { ServerEditor() }
    }

    // MARK: Library

    private var librarySection: some View {
        Section {
            serverRow
            LabeledContent("Books", value: "\(app.books.count)")
            if app.pendingChanges > 0 {
                Label(app.pendingChanges == 1 ? "1 change waiting" : "\(app.pendingChanges) changes waiting", systemImage: "arrow.triangle.2.circlepath")
                    .foregroundStyle(palette.secondary)
                    .accessibilityIdentifier("settings-pending")
            }
            if let problem = app.libraryProblem, !app.libraryOffline {
                Text(problem).font(.footnote).foregroundStyle(palette.danger)
            }
            Button {
                Task { await app.sync() }
            } label: {
                HStack {
                    Text("Sync now")
                    Spacer()
                    if app.isSyncing { ProgressView() }
                }
            }
            .disabled(app.isSyncing)
            .accessibilityIdentifier("settings-sync")
        } header: {
            Text("Library")
        } footer: {
            Text("Your books and notes live on your Mastisk. This phone keeps a copy so it works offline, and sends changes when it can.")
        }
    }

    /// The address, how it is going, and the way to change it: one row.
    private var serverRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Server")
                Text(app.hubAddress.address.map { SyncExplainer.display(address: $0.url) } ?? "Not set")
                    .font(.subheadline).foregroundStyle(palette.secondary)
                    .lineLimit(1).minimumScaleFactor(0.8)
                HStack(spacing: 5) {
                    Image(systemName: status.symbol)
                    Text(status.text)
                }
                .font(.footnote).foregroundStyle(status.isGood ? palette.positive : palette.secondary)
                    .accessibilityIdentifier("settings-last-sync")
            }
            Spacer(minLength: 8)
            Button("Edit") { editing = true }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("settings-edit-server")
        }
    }

    private var status: (text: String, symbol: String, isGood: Bool) {
        if app.hubAddress.address == nil { return ("Add your Mastisk's address", "exclamationmark.circle", false) }
        if app.libraryOffline { return ("Not reachable", "wifi.slash", false) }
        guard let last = app.lastLibrarySync else { return ("Not synced yet", "circle.dashed", false) }
        return ("Connected, synced \(HubAge.text(since: last, now: Date()))", "checkmark.circle.fill", true)
    }
}

/// Where Mastisk is. Opened from the server row's Edit.
private struct ServerEditor: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var typed = ""
    @State private var connection: ConnectionResult?
    @State private var isTesting = false

    private var isChanged: Bool { typed.trimmingCharacters(in: .whitespaces) != app.manualAddress }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Address", text: $typed, prompt: Text("my-mac.example.ts.net:8443").foregroundStyle(palette.secondary))
                        .accessibilityIdentifier("settings-address")
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .submitLabel(.done)
                        .onSubmit(save)
                    Button {
                        Task { await test() }
                    } label: {
                        HStack {
                            Text("Test connection")
                            Spacer()
                            if isTesting { ProgressView() }
                        }
                    }
                    .disabled(isTesting)
                    if let connection {
                        Label(connection.text, systemImage: connection.isOK ? "checkmark.circle" : "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(connection.isOK ? palette.positive : palette.danger)
                    }
                    if let problem = app.hubProblem {
                        Text(problem).font(.footnote).foregroundStyle(palette.danger)
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        if let note = app.hubAddress.note { Text(note) }
                        Text("Mastisk is reached over your private tailnet, so Tailscale must be on for this phone. Only https:// addresses work.")
                    }
                }
            }
            .pageBackground(palette)
            .navigationTitle("Server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Save", action: save)
                        .disabled(!isChanged)
                        .accessibilityIdentifier("settings-save-address")
                }
            }
            .onAppear { typed = app.manualAddress.isEmpty ? (app.hubAddress.address?.url.absoluteString ?? "") : app.manualAddress }
        }
    }

    private func save() {
        guard isChanged else { return }
        Task {
            await app.saveManualAddress(typed)
            dismiss()
            await app.sync()
        }
    }

    private func test() async {
        isTesting = true
        defer { isTesting = false }
        connection = await app.testConnection(typed: typed)
    }
}
