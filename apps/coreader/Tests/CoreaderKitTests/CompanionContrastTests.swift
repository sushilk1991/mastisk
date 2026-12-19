import Testing
@testable import CoreaderKit

@Suite struct CompanionContrastTests {
    @Test func ratioMatchesTheDefinition() {
        #expect(abs(Contrast.ratio(0x000000, 0xFFFFFF) - 21) < 0.001)
        #expect(abs(Contrast.ratio(0xFFFFFF, 0xFFFFFF) - 1) < 0.001)
        // Symmetric, and the well-known grey (#767676 on white is the 4.5:1 edge).
        #expect(Contrast.ratio(0x767676, 0xFFFFFF) == Contrast.ratio(0xFFFFFF, 0x767676))
        #expect(Contrast.ratio(0x767676, 0xFFFFFF) > 4.5 && Contrast.ratio(0x777777, 0xFFFFFF) > 4.4)
    }

    /// Every text colour on every background it is drawn on, in every theme. Small captions
    /// use `secondary` and `tertiary`, so they are held to the body-text limit too.
    @Test func everyTextColourIsReadableOnEveryBackground() {
        for (theme, tokens) in ThemeTokens.all {
            for text in tokens.textColours {
                for background in tokens.backgrounds {
                    let ratio = Contrast.ratio(text.hex, background.hex)
                    #expect(ratio >= Contrast.bodyText, "\(theme): \(text.name) on \(background.name) is \(ratio)")
                }
            }
            let onSelection = Contrast.ratio(tokens.ink, tokens.selection)
            #expect(onSelection >= Contrast.bodyText, "\(theme): ink on selection is \(onSelection)")
        }
    }

    @Test func whiteLabelsReadOnTheButtonFill() {
        for (theme, tokens) in ThemeTokens.all {
            let ratio = Contrast.ratio(0xFFFFFF, tokens.accentFill)
            #expect(ratio >= Contrast.bodyText, "\(theme): white on accentFill is \(ratio)")
        }
    }

    @Test func largeTitlesNeedLess() {
        for (theme, tokens) in ThemeTokens.all {
            for background in tokens.backgrounds {
                #expect(Contrast.ratio(tokens.ink, background.hex) >= Contrast.largeText, "\(theme)")
            }
        }
    }
}
