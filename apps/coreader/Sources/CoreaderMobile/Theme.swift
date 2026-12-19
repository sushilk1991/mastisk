import CoreaderKit
import SwiftUI

// Palette and type scale re-declared from the Mac app's Design/Theme.swift (that file is
// macOS-side and stays where it is). Same values, so the phone and the Mac read alike.

enum ReaderTheme: String, CaseIterable, Identifiable, Codable {
    /// Paper by day, night in dark mode.
    case automatic, paper, sepia, dusk, night

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .paper: "Paper"
        case .sepia: "Sepia"
        case .dusk: "Dusk"
        case .night: "Night"
        }
    }

    /// The concrete theme for the current appearance.
    func resolved(_ scheme: ColorScheme) -> ReaderTheme {
        self == .automatic ? (scheme == .dark ? .night : .paper) : self
    }

    var isDark: Bool { self == .dusk || self == .night }

    var palette: Palette {
        switch self {
        case .automatic, .paper: Palette(.paper)
        case .sepia: Palette(.sepia)
        case .dusk: Palette(.dusk)
        case .night: Palette(.night)
        }
    }
}

struct Palette {
    let page: Color
    let surface: Color
    let raised: Color
    let ink: Color
    let secondary: Color
    let tertiary: Color
    let rule: Color
    let accent: Color
    let accentFill: Color
    let selection: Color
    /// Problems and good news in text. The system red and green are too pale for small text.
    let danger: Color
    let positive: Color
    let hex: [String: String]

    /// The values live in `ThemeTokens` (core), where a test checks their contrast.
    init(_ t: ThemeTokens) {
        page = Color(hex: t.page)
        surface = Color(hex: t.surface)
        raised = Color(hex: t.raised)
        ink = Color(hex: t.ink)
        secondary = Color(hex: t.secondary)
        tertiary = Color(hex: t.tertiary)
        rule = Color(hex: t.rule)
        accent = Color(hex: t.accent)
        accentFill = Color(hex: t.accentFill)
        selection = Color(hex: t.selection)
        danger = Color(hex: t.danger)
        positive = Color(hex: t.positive)
        func css(_ v: UInt32) -> String { String(format: "#%06X", v) }
        hex = ["page": css(t.page), "ink": css(t.ink), "accent": css(t.accent), "selection": css(t.selection), "rule": css(t.rule)]
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

private struct PaletteKey: EnvironmentKey {
    static let defaultValue = ReaderTheme.paper.palette
}

extension EnvironmentValues {
    var palette: Palette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }
}

/// Every size here is a design size at the default text setting. It is mapped to the
/// nearest system text style, so all text grows and shrinks with Dynamic Type.
enum Typo {
    static func style(for size: CGFloat) -> Font.TextStyle {
        switch size {
        case ..<12.5: .caption
        case ..<14: .footnote
        case ..<15.5: .subheadline
        case ..<16.5: .callout
        case ..<19: .body
        case ..<21: .title3
        case ..<25: .title2
        case ..<31: .title
        default: .largeTitle
        }
    }
    static func display(_ size: CGFloat, weight: Font.Weight = .medium) -> Font {
        .system(style(for: size), design: .serif, weight: weight)
    }
    static func serif(_ size: CGFloat, italic: Bool = false) -> Font {
        let font = Font.custom("Iowan Old Style", size: size, relativeTo: style(for: size))
        return italic ? font.italic() : font
    }
    static func ui(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(style(for: size), design: .default, weight: weight)
    }
    static func label() -> Font {
        .system(.caption, design: .default, weight: .semibold)
    }
}

/// A line limit that gives way at the accessibility text sizes: text that fits in two
/// lines at the default size is shown whole when the person has asked for large text.
private struct ScaledLineLimit: ViewModifier {
    let limit: Int
    @Environment(\.dynamicTypeSize) private var size

    func body(content: Content) -> some View {
        content.lineLimit(size.isAccessibilitySize ? nil : limit)
    }
}

extension View {
    func lines(_ limit: Int) -> some View { modifier(ScaledLineLimit(limit: limit)) }

    /// At least the 44 pt the touch guidelines ask for, hit-testable across the whole area.
    func tapTarget() -> some View {
        frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
    }

    /// Section label: small, tracked, uppercase.
    func sectionLabel(_ palette: Palette) -> some View {
        font(Typo.label()).tracking(0.8).textCase(.uppercase).foregroundStyle(palette.tertiary)
            .accessibilityAddTraits(.isHeader)
    }

    /// Lists and forms sit on the theme's page, not the system grey.
    func pageBackground(_ palette: Palette) -> some View {
        scrollContentBackground(.hidden).background(palette.page)
    }
}

extension HighlightColor {
    var color: Color {
        switch self {
        case .yellow: Color(hex: 0xF5C518)
        case .green: Color(hex: 0x6FBF73)
        case .blue: Color(hex: 0x5AA9F0)
        case .pink: Color(hex: 0xF07AA8)
        case .purple: Color(hex: 0xA784F0)
        }
    }
}

/// One highlight colour as a dot: 44 pt to hit, named for VoiceOver, ringed when chosen.
struct HighlightDot: View {
    let color: HighlightColor
    let selected: Bool
    let action: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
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

/// Sets the palette for everything below from the system appearance.
struct ThemedRoot<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @ViewBuilder var content: Content

    var body: some View {
        let palette = ReaderTheme.automatic.resolved(scheme).palette
        content
            .environment(\.palette, palette)
            .tint(palette.accent)
            .background(palette.page.ignoresSafeArea())
    }
}
