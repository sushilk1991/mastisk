import CoreaderKit
import CoreaderUI
import SwiftUI

/// One record's page (a project, a person...): what was saved shows at once, then a refresh,
/// with the offline strip and the failure state every Mastisk screen shares. `make` builds the
/// model once the Mastisk store exists.
struct HubRecordPage<Value: Sendable & Equatable, Content: View>: View {
    let make: (HubStore) -> HubListModel<Value>
    @ViewBuilder var content: (Value, HubListModel<Value>) -> Content
    @Environment(AppModel.self) private var app
    @State private var model: HubListModel<Value>?

    var body: some View {
        Group {
            if let model {
                VStack(spacing: 0) {
                    HubBannerStack(banners: model.state.banners(status: app.hubStatus), openSync: { app.hubSheet = .sync })
                    HubListState(model: model) { value in content(value, model) }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            if model == nil, let hub = app.hub { model = make(hub) }
            await model?.loadIfStale()
        }
    }
}

/// A row in a list of records: a name, one quiet line under it, and what trails (a chip, a
/// count, a figure).
struct PersonalRow<Trailing: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder var trailing: Trailing
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Typo.ui(16, weight: .medium)).foregroundStyle(palette.ink).lines(2)
                Text(subtitle).font(Typo.ui(12)).foregroundStyle(palette.tertiary)
            }
            Spacer(minLength: 8)
            trailing
        }
        .frame(minHeight: 44)
    }
}

/// A line under a list when the last write was refused or Mastisk could not be reached.
struct ProblemSection: View {
    let text: String?
    @Environment(\.palette) private var palette

    var body: some View {
        if let text {
            Section { Text(text).font(Typo.ui(13)).foregroundStyle(palette.danger).accessibilityIdentifier("write-problem") }
        }
    }
}

enum PersonalFormat {
    /// "Sun 20 Dec" for a `YYYY-MM-DD` (or a datetime beginning with one).
    static func day(_ text: String?) -> String? {
        guard let text, text.count >= 10 else { return nil }
        return TodoDay.short(TodoDay.day(of: text), today: TodoDay.string(Date()))
    }

    static func number(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...2)))
    }

    static func hours(_ value: Double) -> String {
        "\(value.formatted(.number.precision(.fractionLength(0...2)))) h"
    }
}
