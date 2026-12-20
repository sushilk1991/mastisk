import CoreaderKit
import SwiftUI

/// Reading surface themes. The whole window takes its colours from the active theme so the
/// chrome never fights the page. The values live in `ThemeTokens` (core), where a test pins
/// their contrast.
public enum ReaderTheme: String, CaseIterable, Identifiable, Codable, Sendable {
    /// Paper by day, night in dark mode.
    case automatic, paper, sepia, dusk, night

    public var id: String { rawValue }

    /// The four themes with a palette of their own: what a picker on the Mac offers.
    public static let concrete: [ReaderTheme] = [.paper, .sepia, .dusk, .night]

    public var title: String {
        switch self {
        case .automatic: "Automatic"
        case .paper: "Paper"
        case .sepia: "Sepia"
        case .dusk: "Dusk"
        case .night: "Night"
        }
    }

    /// The concrete theme for the current appearance.
    public func resolved(_ scheme: ColorScheme) -> ReaderTheme {
        self == .automatic ? (scheme == .dark ? .night : .paper) : self
    }

    public var isDark: Bool { self == .dusk || self == .night }

    public var palette: Palette {
        switch self {
        case .automatic, .paper: Palette(.paper)
        case .sepia: Palette(.sepia)
        case .dusk: Palette(.dusk)
        case .night: Palette(.night)
        }
    }
}

public struct Palette: Sendable {
    public let page: Color
    public let surface: Color
    public let raised: Color
    public let ink: Color
    public let secondary: Color
    public let tertiary: Color
    public let rule: Color
    public let accent: Color
    /// Behind white labels on prominent buttons.
    public let accentFill: Color
    public let selection: Color
    /// Problems and good news in text. The system red and green are too pale for small text.
    public let danger: Color
    public let positive: Color
    /// CSS colours for the web reader.
    public let hex: [String: String]

    public init(_ t: ThemeTokens) {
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
        hex = ["page": css(t.page), "ink": css(t.ink), "accent": css(t.accent), "selection": css(t.selection), "rule": css(t.rule),
               "surface": css(t.surface), "raised": css(t.raised), "secondary": css(t.secondary), "tertiary": css(t.tertiary), "danger": css(t.danger)]
    }
}

public extension Color {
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

public extension EnvironmentValues {
    var palette: Palette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }
}

public extension HighlightColor {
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

/// Sets the palette for everything below from the system appearance.
public struct ThemedRoot<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @ViewBuilder var content: Content

    public init(@ViewBuilder content: () -> Content) { self.content = content() }

    public var body: some View {
        let palette = ReaderTheme.automatic.resolved(scheme).palette
        content
            .environment(\.palette, palette)
            .tint(palette.accent)
            .background(palette.page.ignoresSafeArea())
    }
}
