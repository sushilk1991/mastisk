import CoreaderKit
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var typedAddress = ""
    @State private var connection: ConnectionResult?
    @State private var isTesting = false

    var body: some View {
        NavigationStack {
            Form {
                librarySection
                mastiskSection
            }
            .pageBackground(palette)
            .navigationTitle("Settings")
            .onAppear { typedAddress = app.manualAddress }
            .task { await app.refreshPending() }
        }
    }

    // MARK: Library

    private var librarySection: some View {
        Section {
            LabeledContent("Server", value: app.hubAddress.address?.url.absoluteString ?? "Not set")
            LabeledContent("Books", value: "\(app.books.count)")
            LabeledContent("Last sync", value: app.lastLibrarySync.map { HubAge.text(since: $0, now: Date()) } ?? "Never")
                .accessibilityIdentifier("settings-last-sync")
            if app.pendingChanges > 0 {
                Label(app.pendingChanges == 1 ? "1 change waiting" : "\(app.pendingChanges) changes waiting", systemImage: "arrow.triangle.2.circlepath")
                    .foregroundStyle(palette.secondary)
                    .accessibilityIdentifier("settings-pending")
            }
            if app.libraryOffline {
                Text("Mastisk cannot be reached. Everything downloaded still opens; your changes are sent when it can.")
                    .font(.footnote).foregroundStyle(palette.secondary)
            } else if let problem = app.libraryProblem {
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

    // MARK: Mastisk

    private var mastiskSection: some View {
        Section {
            if let address = app.hubAddress.address {
                LabeledContent("Address", value: address.url.absoluteString)
                LabeledContent("From", value: address.source == .manual ? "typed below" : "built into this app")
            } else {
                Text("No address yet.").foregroundStyle(palette.secondary)
            }
            if let note = app.hubAddress.note {
                Text(note).font(.footnote).foregroundStyle(palette.secondary)
            }
            if let problem = app.hubProblem {
                Text(problem).font(.footnote).foregroundStyle(palette.danger)
            }
            TextField("Address", text: $typedAddress, prompt: Text("my-mac.example.ts.net:8443").foregroundStyle(palette.secondary))
                .accessibilityIdentifier("settings-address")
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .submitLabel(.done)
                .onSubmit { save() }
            Button("Save address") { save() }
                .accessibilityIdentifier("settings-save-address")
                .disabled(typedAddress.trimmingCharacters(in: .whitespaces) == app.manualAddress)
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
        } header: {
            Text("Mastisk")
        } footer: {
            Text("Mastisk is reached over your private tailnet, so Tailscale must be on for this phone. Only https:// addresses work.")
        }
    }

    private func save() {
        connection = nil
        Task { await app.saveManualAddress(typedAddress) }
    }

    private func test() async {
        isTesting = true
        defer { isTesting = false }
        connection = await app.testConnection(typed: typedAddress)
    }
}
