import Foundation

/// WCAG 2.x contrast, so the phone's colours are checked by a test rather than by eye.
public enum Contrast {
    /// Relative luminance of an sRGB colour given as 0xRRGGBB.
    public static func luminance(_ hex: UInt32) -> Double {
        func channel(_ shift: UInt32) -> Double {
            let c = Double((hex >> shift) & 0xFF) / 255
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
    }

    /// 1 (identical) to 21 (black on white).
    public static func ratio(_ a: UInt32, _ b: UInt32) -> Double {
        let (la, lb) = (luminance(a), luminance(b))
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// Body and secondary text must reach this; large titles (18 pt+ or 14 pt bold) 3.
    public static let bodyText = 4.5
    public static let largeText = 3.0
}

/// The phone's colours as 0xRRGGBB, one set per reading theme. The app builds its palette
/// from these, and `CompanionContrastTests` pins every text colour on every background.
public struct ThemeTokens: Sendable, Equatable {
    public var page, surface, raised, selection: UInt32
    public var ink, secondary, tertiary, accent, danger, positive: UInt32
    public var rule: UInt32
    /// Behind white labels on prominent buttons. `accent` is tuned as text on the page, which
    /// on the dark themes is too light for white to read on.
    public var accentFill: UInt32

    public static let paper = ThemeTokens(
        page: 0xFBF8F1, surface: 0xF3EEE3, raised: 0xFFFDF8, selection: 0xF2D9A6,
        ink: 0x1F1B16, secondary: 0x5F564B, tertiary: 0x72695C, accent: 0xB3402A,
        danger: 0xB3261E, positive: 0x1F6B3A, rule: 0xE2DACB, accentFill: 0xB3402A)
    public static let sepia = ThemeTokens(
        page: 0xF4E9D3, surface: 0xEADDC2, raised: 0xFAF1DE, selection: 0xE6C98C,
        ink: 0x3A2D1E, secondary: 0x5E4E38, tertiary: 0x6D5E47, accent: 0x9A4A1F,
        danger: 0xA8231B, positive: 0x25683A, rule: 0xD9C8A6, accentFill: 0x9A4A1F)
    public static let dusk = ThemeTokens(
        page: 0x26231F, surface: 0x1E1C19, raised: 0x302C27, selection: 0x5A4A2E,
        ink: 0xE4DCCD, secondary: 0xB0A798, tertiary: 0xA0988A, accent: 0xE08A5B,
        danger: 0xFF8A7D, positive: 0x7FD08C, rule: 0x3A352F, accentFill: 0xB5502D)
    public static let night = ThemeTokens(
        page: 0x121110, surface: 0x0B0A09, raised: 0x1B1917, selection: 0x4A3D26,
        ink: 0xC9C2B4, secondary: 0x9D9588, tertiary: 0x8F877B, accent: 0xD9805A,
        danger: 0xF2877B, positive: 0x73C47F, rule: 0x26231F, accentFill: 0xB5502D)

    public static let all: [(name: String, tokens: ThemeTokens)] = [
        ("paper", paper), ("sepia", sepia), ("dusk", dusk), ("night", night),
    ]

    /// Colours text is drawn in, and the colours it sits on.
    public var textColours: [(name: String, hex: UInt32)] {
        [("ink", ink), ("secondary", secondary), ("tertiary", tertiary), ("accent", accent),
         ("danger", danger), ("positive", positive)]
    }
    public var backgrounds: [(name: String, hex: UInt32)] {
        [("page", page), ("surface", surface), ("raised", raised)]
    }
}
