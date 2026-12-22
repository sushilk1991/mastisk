import SwiftUI

/// Every size here is a design size at the default text setting. On iOS it is mapped to the
/// nearest system text style, so all text grows and shrinks with Dynamic Type. The Mac keeps
/// its fixed scale (macOS text styles are smaller and do not scale).
public enum Typo {
    #if os(iOS)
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
    #endif

    /// A serif for titles and quotes.
    public static func display(_ size: CGFloat, weight: Font.Weight = .medium) -> Font {
        #if os(iOS)
        .system(style(for: size), design: .serif, weight: weight)
        #else
        .system(size: size, weight: weight, design: .serif)
        #endif
    }

    public static func serif(_ size: CGFloat, italic: Bool = false) -> Font {
        #if os(iOS)
        let font = Font.custom("Iowan Old Style", size: size, relativeTo: style(for: size))
        #else
        let font = Font.custom("Iowan Old Style", size: size)
        #endif
        return italic ? font.italic() : font
    }

    /// The system face, for controls and body text.
    public static func ui(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        #if os(iOS)
        .system(style(for: size), design: .default, weight: weight)
        #else
        // Nothing on the Mac is set smaller than this: it is read from further away than a phone.
        .system(size: max(size, 12), weight: weight)
        #endif
    }

    /// Code and diagram source.
    public static func mono(_ size: CGFloat) -> Font {
        #if os(iOS)
        .system(style(for: size), design: .monospaced)
        #else
        .system(size: size, design: .monospaced)
        #endif
    }

    public static func label() -> Font {
        #if os(iOS)
        .system(.caption, design: .default, weight: .semibold)
        #else
        .system(size: 11.5, weight: .semibold)
        #endif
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

public extension View {
    func lines(_ limit: Int) -> some View { modifier(ScaledLineLimit(limit: limit)) }

    /// At least the 44 pt the touch guidelines ask for, hit-testable across the whole area.
    func tapTarget() -> some View {
        frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
    }

    /// Section label: small, tracked, uppercase.
    func sectionLabel(_ palette: Palette) -> some View {
        font(Typo.label()).tracking(1).textCase(.uppercase).foregroundStyle(palette.tertiary)
            .accessibilityAddTraits(.isHeader)
    }

    /// Lists and forms sit on the theme's page, not the system grey.
    func pageBackground(_ palette: Palette) -> some View {
        scrollContentBackground(.hidden).background(palette.page)
    }
}
