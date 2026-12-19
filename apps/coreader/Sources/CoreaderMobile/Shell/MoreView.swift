import CoreaderUI
import SwiftUI

/// The More tab's list: every section that has no tab of its own.
struct MoreView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var palette

    var body: some View {
        List {
            ForEach(groups) { group in
                Section {
                    ForEach(group.sections) { section in
                        if section.isSheet {
                            Button { app.hubSheet = .capture } label: { row(section) }
                        } else {
                            NavigationLink(value: AppRoute.section(section)) { row(section) }
                        }
                    }
                } header: {
                    SectionHeader(group.title)
                }
            }
        }
        .listStyle(.insetGrouped)
        .pageBackground(palette)
        .navigationTitle(AppSection.more.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var groups: [AppSection.Group] {
        AppSection.groups.compactMap { group in
            let rest = group.sections.filter { !AppSection.tabs.contains($0) }
            return rest.isEmpty ? nil : AppSection.Group(title: group.title, sections: rest)
        }
    }

    private func row(_ section: AppSection) -> some View {
        ListRow(section.title, symbol: section.symbol)
            .accessibilityIdentifier("more-\(section.rawValue)")
    }
}
