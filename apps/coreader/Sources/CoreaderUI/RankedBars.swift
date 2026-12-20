import SwiftUI

/// A short ranking as bars: a name, a bar sized against the largest value, the figure. Plain
/// views rather than a chart so the rows wrap with large text and read as one sentence each.
public struct RankedBars: View {
    public struct Item: Identifiable, Sendable {
        public var id: String
        public var label: String
        public var value: Int
        public var tint: Color?
        public init(id: String? = nil, label: String, value: Int, tint: Color? = nil) {
            self.id = id ?? label
            self.label = label
            self.value = value
            self.tint = tint
        }
    }

    private let items: [Item]
    @Environment(\.palette) private var palette

    public init(_ items: [Item]) { self.items = items }

    public var body: some View {
        let top = max(items.map(\.value).max() ?? 1, 1)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(item.label).font(Typo.ui(14)).foregroundStyle(palette.ink).lineLimit(2)
                        Spacer(minLength: 8)
                        Text(item.value.formatted()).font(Typo.ui(14, weight: .medium).monospacedDigit()).foregroundStyle(palette.secondary)
                    }
                    GeometryReader { proxy in
                        Capsule().fill((item.tint ?? palette.accent).opacity(0.85))
                            .frame(width: max(proxy.size.width * Double(item.value) / Double(top), 4))
                    }
                    .frame(height: 8)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(item.label)
                .accessibilityValue(item.value.formatted())
            }
        }
    }
}
