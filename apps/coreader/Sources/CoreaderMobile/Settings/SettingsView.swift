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
                Section {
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
                } footer: {
                    Text(syncFooter)
                }
            }
            .pageBackground(palette)
            .navigationTitle("Settings")
            .onAppear { typedAddress = app.manualAddress }
        }
    }

    // MARK: Library

    private var librarySection: some View {
        Section {
            switch app.libraryState {
            case .ready(let root):
                LabeledContent("Folder", value: root.lastPathComponent)
                Text(root.path)
                    .font(.footnote)
                    .foregroundStyle(palette.tertiary)
                    .textSelection(.enabled)
                LabeledContent("Books", value: "\(app.books.count)")
            case .notChosen:
                Text("No folder chosen yet.").foregroundStyle(palette.secondary)
            case .notReachable(let why):
                Text(why).foregroundStyle(palette.danger)
            }
            ChooseFolderButton()
        } header: {
            Text("Library")
        } footer: {
            Text("The Coreader folder in iCloud Drive, shared with your Mac. Books and notes are plain files in it; there is no other copy.")
        }
    }

    // MARK: Mastisk

    private var mastiskSection: some View {
        Section {
            if let address = app.hubAddress.address {
                LabeledContent("Address", value: address.url.absoluteString)
                LabeledContent("From", value: address.source == .hubFile ? "hub.json from your Mac" : "typed below")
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
            Text("Mastisk is reached over your private tailnet, so Tailscale must be on for this phone. Your Mac writes the address into the library (hub.json); type one only if it has not. Only https:// addresses work.")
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

    private var syncFooter: String {
        guard let last = app.lastSync else { return "Not synced yet in this run of the app." }
        return "Last synced \(HubAge.text(since: last, now: Date()))."
    }
}
