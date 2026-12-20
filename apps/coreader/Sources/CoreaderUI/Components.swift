import CoreaderKit
import SwiftUI

/// A padded container on the theme's surface colour: the one look for a field, a group of
/// figures or a banner that sits on the page.
public struct Card<Content: View>: View {
    private let padding: CGFloat
    private let content: Content
    @Environment(\.palette) private var palette

    public init(padding: CGFloat = 12, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }

    public var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// A small tracked heading with an optional action at the trailing edge ("See all").
public struct SectionHeader: View {
    private let title: String
    private let actionTitle: String?
    private let action: (() -> Void)?
    @Environment(\.palette) private var palette

    public init(_ title: String, actionTitle: String? = nil, action: (() -> Void)? = nil) {
        self.title = title
        self.actionTitle = actionTitle
        self.action = action
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).sectionLabel(palette)
            Spacer(minLength: 8)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .font(Typo.ui(13, weight: .medium))
                    .buttonStyle(.borderless)
            }
        }
    }
}

/// What a screen shows when there is nothing to list, or it could not load. `problem`
/// colours the symbol as an error and is what the retry action belongs to.
public struct EmptyState: View {
    public enum Tone: Sendable { case neutral, problem }

    private let symbol: String
    private let title: String
    private let message: String?
    private let tone: Tone
    private let actionTitle: String?
    private let action: (() -> Void)?
    @Environment(\.palette) private var palette

    public init(symbol: String, title: String, message: String? = nil, tone: Tone = .neutral,
                actionTitle: String? = nil, action: (() -> Void)? = nil) {
        self.symbol = symbol
        self.title = title
        self.message = message
        self.tone = tone
        self.actionTitle = actionTitle
        self.action = action
    }

    public var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(tone == .problem ? palette.danger : palette.tertiary)
                .accessibilityHidden(true)
            Text(title)
                .font(Typo.display(22))
                .foregroundStyle(palette.ink)
                .multilineTextAlignment(.center)
            if let message {
                Text(message)
                    .font(Typo.ui(15))
                    .foregroundStyle(palette.secondary)
                    .multilineTextAlignment(.center)
            }
            if let actionTitle, let action {
                Button(actionTitle, action: action).buttonStyle(.bordered)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
    }
}

/// A short label in a capsule: a tag, a filter. Wrap it in a `Button` when it can be tapped.
public struct Chip: View {
    private let title: String
    private let symbol: String?
    private let dot: Color?
    private let isSelected: Bool
    @Environment(\.palette) private var palette

    /// `dot` is a small colour key in front of the title, for a chip that stands for a colour
    /// on a chart or map.
    public init(_ title: String, symbol: String? = nil, dot: Color? = nil, isSelected: Bool = false) {
        self.title = title
        self.symbol = symbol
        self.dot = dot
        self.isSelected = isSelected
    }

    public var body: some View {
        HStack(spacing: 4) {
            if let dot { Circle().fill(dot).frame(width: 9, height: 9).overlay(Circle().strokeBorder(.white.opacity(isSelected ? 0.9 : 0), lineWidth: 1)).accessibilityHidden(true) }
            if let symbol { Image(systemName: symbol).accessibilityHidden(true) }
            Text(title).lineLimit(1)
        }
        .font(Typo.ui(13, weight: .medium))
        .foregroundStyle(isSelected ? Color.white : palette.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(isSelected ? palette.accentFill : palette.surface, in: Capsule())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A switch that shows or hides one kind of thing on a chart or map: a big dot in the kind's
/// colour, its name and a count. On, it is tinted with the kind's colour and carries a check;
/// off, it is an outline with a hollow dot and struck-through text, so the state reads without
/// colour. Wrap it in a `Button`.
public struct FilterChip: View {
    private let title: String
    private let count: Int
    private let tint: Color
    private let isOn: Bool
    @Environment(\.palette) private var palette

    public init(_ title: String, count: Int, tint: Color, isOn: Bool) {
        self.title = title
        self.count = count
        self.tint = tint
        self.isOn = isOn
    }

    public var body: some View {
        HStack(spacing: 6) {
            ZStack {
                Circle().strokeBorder(tint, lineWidth: 2).frame(width: 14, height: 14)
                if isOn { Circle().fill(tint).frame(width: 14, height: 14) }
            }
            .accessibilityHidden(true)
            Text(title).strikethrough(!isOn)
            Text(count.formatted()).monospacedDigit().foregroundStyle(isOn ? palette.secondary : palette.tertiary)
        }
        .font(Typo.ui(13, weight: .medium))
        .foregroundStyle(isOn ? palette.ink : palette.tertiary)
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(minHeight: 36)
        .background(isOn ? tint.opacity(0.16) : Color.clear, in: Capsule())
        .overlay(Capsule().strokeBorder(isOn ? tint : palette.tertiary.opacity(0.5), style: StrokeStyle(lineWidth: isOn ? 1.5 : 1, dash: isOn ? [] : [3, 3])))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// One figure over its label: "12" / "min read". It fills the height it is given, so tiles
/// set side by side in `StatTiles` share one height.
public struct StatTile: View {
    private let value: String
    private let label: String
    @Environment(\.palette) private var palette

    public init(value: String, label: String) {
        self.value = value
        self.label = label
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(Typo.display(18, weight: .semibold).monospacedDigit()).foregroundStyle(palette.ink)
            Text(label).font(Typo.ui(12)).foregroundStyle(palette.secondary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// A row of figures: equal widths across the whole width and one height. Labels stay on one
/// line when they fit; otherwise they wrap, all tiles growing together; at the accessibility
/// text sizes the tiles stack.
public struct StatTiles: View {
    private let items: [(value: String, label: String)]
    private let tileIdentifier: String
    @Environment(\.dynamicTypeSize) private var typeSize

    /// `tileIdentifier` is each tile's accessibility identifier, for UI tests.
    public init(_ items: [(value: String, label: String)], tileIdentifier: String = "stat-tile") {
        self.items = items
        self.tileIdentifier = tileIdentifier
    }

    public var body: some View {
        if typeSize.isAccessibilitySize {
            VStack(spacing: 8) { tiles(lineLimit: nil) }
        } else {
            ViewThatFits(in: .horizontal) {
                row(lineLimit: 1)
                row(lineLimit: 2)
            }
        }
    }

    private func row(lineLimit: Int) -> some View {
        HStack(alignment: .top, spacing: 8) { tiles(lineLimit: lineLimit) }
            .fixedSize(horizontal: false, vertical: true)
    }

    private func tiles(lineLimit: Int?) -> some View {
        ForEach(items.indices, id: \.self) { index in
            StatTile(value: items[index].value, label: items[index].label)
                .lineLimit(lineLimit)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier(tileIdentifier)
        }
    }
}

/// A row for a list or a settings-style menu: symbol, title with an optional second line, a
/// trailing figure and an optional count badge. Put it inside a `NavigationLink` or `Button`.
public struct ListRow: View {
    private let title: String
    private let subtitle: String?
    private let symbol: String?
    private let detail: String?
    private let badge: Int
    @Environment(\.palette) private var palette

    public init(_ title: String, subtitle: String? = nil, symbol: String? = nil, detail: String? = nil, badge: Int = 0) {
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.detail = detail
        self.badge = badge
    }

    public var body: some View {
        HStack(spacing: 12) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.title3)
                    .foregroundStyle(palette.accent)
                    .frame(width: 28)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Typo.ui(16)).foregroundStyle(palette.ink)
                if let subtitle {
                    Text(subtitle).font(Typo.ui(13)).foregroundStyle(palette.secondary).lines(2)
                }
            }
            Spacer(minLength: 8)
            if let detail { Text(detail).font(Typo.ui(14)).foregroundStyle(palette.secondary) }
            if badge > 0 {
                Text("\(badge)")
                    .font(Typo.ui(12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(palette.accentFill, in: Capsule())
                    .accessibilityLabel("\(badge) need attention")
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }
}

/// One highlight colour as a dot: 44 pt to hit, named for VoiceOver, ringed when chosen.
public struct HighlightDot: View {
    private let color: HighlightColor
    private let selected: Bool
    private let action: () -> Void
    @Environment(\.palette) private var palette

    public init(color: HighlightColor, selected: Bool, action: @escaping () -> Void) {
        self.color = color
        self.selected = selected
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Circle().fill(color.color).frame(width: 30, height: 30)
                .overlay(Circle().stroke(selected ? palette.ink : .clear, lineWidth: 2).padding(-3))
                .tapTarget()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(color.rawValue.capitalized) highlight")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("color-\(color.rawValue)")
    }
}
