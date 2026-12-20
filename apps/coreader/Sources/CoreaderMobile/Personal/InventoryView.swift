import CoreaderKit
import CoreaderUI
import SwiftUI

/// Things owned, with what they are worth. Filter by status, search by name or place.
struct InventoryView: View {
    let model: HubListModel<HubInventory>
    let openSync: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette
    @State private var search = ""
    @State private var status: String?

    private static let statuses = ["owned", "sold", "discarded"]

    var body: some View {
        VStack(spacing: 0) {
            HubBannerStack(banners: model.state.banners(status: app.hubStatus), openSync: openSync)
            HubListState(model: model) { inventory in
                if inventory.items.isEmpty {
                    EmptyState(symbol: AppSection.inventory.symbol, title: "Nothing in the inventory",
                               message: "Things you record in Mastisk, such as a camera or a chair, show here with their value.")
                } else {
                    list(inventory)
                }
            }
        }
        .task { await model.loadIfStale() }
    }

    private func list(_ inventory: HubInventory) -> some View {
        let shown = inventory.items.filter { item in
            (status == nil || item.status == status)
                && (search.isEmpty || [item.name, item.location ?? ""].contains { $0.localizedCaseInsensitiveContains(search) })
        }
        return List {
            Section {
                StatTiles([
                    (PersonalFormat.number(inventory.totalValue), "Total value"),
                    ("\(inventory.items.filter { $0.status == "owned" }.count)", "Owned"),
                    ("\(inventory.items.count)", "Items"),
                ])
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        chip("All", nil)
                        ForEach(Self.statuses, id: \.self) { chip($0.capitalized, $0) }
                    }
                }
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                .listRowBackground(Color.clear)
            }
            Section {
                if shown.isEmpty { Text("No items match.").foregroundStyle(palette.secondary) }
                ForEach(shown) { item in
                    NavigationLink(value: AppRoute.inventoryItem(item.id)) { row(item) }
                        .accessibilityIdentifier("inventory-row")
                }
            }
        }
        .listStyle(.insetGrouped)
        .accessibilityIdentifier("inventory-list")
        .pageBackground(palette)
        .searchable(text: $search, prompt: "Search items")
        .refreshable { await model.reload() }
    }

    private func chip(_ title: String, _ value: String?) -> some View {
        Button { status = value } label: { Chip(title, isSelected: status == value).tapTarget() }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityAddTraits(status == value ? .isSelected : [])
    }

    private func row(_ item: HubInventoryItem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(Typo.ui(16)).foregroundStyle(palette.ink).lines(2)
                Text(InventoryText.subtitle(item)).font(Typo.ui(12)).foregroundStyle(palette.tertiary)
            }
            Spacer(minLength: 8)
            if let value = item.value { Text(PersonalFormat.number(value)).font(Typo.ui(15).monospacedDigit()).foregroundStyle(palette.secondary) }
        }
        .frame(minHeight: 44)
    }
}

enum InventoryText {
    static func subtitle(_ item: HubInventoryItem) -> String {
        var parts: [String] = []
        if let place = item.location, !place.isEmpty { parts.append(place) }
        if item.status != "owned" { parts.append(item.status.capitalized) }
        if let acquired = PersonalFormat.day(item.acquired) { parts.append("since \(acquired)") }
        return parts.joined(separator: " · ")
    }
}

/// One thing: where it is, when it came, what it is worth, and the notes kept with it.
struct InventoryItemView: View {
    let id: String
    @Environment(\.palette) private var palette

    var body: some View {
        HubRecordPage(make: { hub in
            HubListModel(cached: { await hub.cachedInventoryItem(id) }, refresh: { try await hub.refreshInventoryItem(id) })
        }) { detail, model in
            List {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(detail.item.name).font(Typo.display(22)).foregroundStyle(palette.ink)
                        if let value = detail.item.value {
                            Text(PersonalFormat.number(value)).font(Typo.display(18, weight: .semibold).monospacedDigit()).foregroundStyle(palette.accent)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
                Section {
                    field("Status", detail.item.status.capitalized)
                    field("Location", detail.item.location)
                    field("Acquired", PersonalFormat.day(detail.item.acquired))
                }
                if !detail.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Section("Notes") { MarkdownView(markdown: detail.notes) }
                }
            }
            .listStyle(.insetGrouped)
            .accessibilityIdentifier("inventory-detail")
            .pageBackground(palette)
            .refreshable { await model.reload() }
        }
        .background(palette.page)
        .navigationTitle("Item")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private func field(_ label: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            LabeledContent(label) { Text(value).foregroundStyle(palette.ink) }
                .font(Typo.ui(15))
        }
    }
}
