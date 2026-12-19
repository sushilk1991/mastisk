import Foundation
import Testing
@testable import CoreaderKit

@Suite struct CompanionMarkdownTests {
    @Test func blocksOfAnArticle() {
        let body = """
        # Skills

        Skills **compose**
        across lines.

        - first
        * second
        1. numbered
        ---
        > a quote
        > continues

        ## More
        ```
        let x = 1

        let y = 2
        ```
        Done.
        """
        #expect(MarkdownBlocks.parse(body) == [
            .heading(level: 1, text: "Skills"),
            .paragraph("Skills **compose** across lines."),
            .listItem(marker: "•", text: "first"),
            .listItem(marker: "•", text: "second"),
            .listItem(marker: "1.", text: "numbered"),
            .rule,
            .quote("a quote continues"),
            .heading(level: 2, text: "More"),
            .code("let x = 1\n\nlet y = 2"),
            .paragraph("Done."),
        ])
    }

    @Test func wikiLinksShowTheirLabel() {
        #expect(MarkdownBlocks.inline("See [[Tool use]] and [[tool-use|Tools]].") == "See Tool use and Tools.")
        #expect(MarkdownBlocks.inline("broken [[link") == "broken [[link")
        #expect(MarkdownBlocks.parse("About [[Prompt caching]]") == [.paragraph("About Prompt caching")])
    }

    @Test func bareAddressesBecomeLinks() {
        let deep = "coreader://open?book=deep-work&a=0a1b2c3d4e5f"
        #expect(MarkdownBlocks.inline("See \(deep) now.") == "See [Open in Coreader](\(deep)) now.")
        #expect(MarkdownBlocks.inline("Read https://example.com/a_b?x=1, then stop.") == "Read [https://example.com/a\\_b?x=1](https://example.com/a_b?x=1), then stop.")
        #expect(MarkdownBlocks.inline("(see https://example.com/page).") == "(see [https://example.com/page](https://example.com/page)).")
        #expect(MarkdownBlocks.inline("https://en.wikipedia.org/wiki/Foo_(bar)") == "[https://en.wikipedia.org/wiki/Foo\\_(bar)](https://en.wikipedia.org/wiki/Foo_%28bar%29)")
        // Already links, and code, stay as written.
        for kept in ["[a](https://example.com)", "[https://example.com](https://example.com)", "<https://example.com>", "`https://example.com`", "[see https://example.com](https://example.com)", "https://"] {
            #expect(MarkdownBlocks.inline(kept) == kept)
        }
    }

    @Test func autolinkedAddressesAreFollowedThroughLinkTarget() throws {
        let text = MarkdownBlocks.inline("Both: coreader://open?book=a&a=0a1b2c3d4e5f and https://example.com/x.")
        let attributed = try AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        let links = attributed.runs.compactMap(\.link).compactMap { LinkTarget.parse($0.absoluteString) }
        #expect(links.count == 2)
        guard case .book = links[0], case .web = links[1] else { Issue.record("wrong targets \(links)"); return }
    }

    @Test func oddInputDoesNotTrap() {
        #expect(MarkdownBlocks.parse("").isEmpty)
        #expect(MarkdownBlocks.parse("```\nnever closed") == [.code("never closed")])
        #expect(MarkdownBlocks.parse("####### seven") == [.paragraph("####### seven")])
        #expect(MarkdownBlocks.parse("#nospace") == [.paragraph("#nospace")])
        #expect(MarkdownBlocks.parse("a\r\n\r\nb") == [.paragraph("a"), .paragraph("b")])
        #expect(MarkdownBlocks.parse("1234. not a list") == [.paragraph("1234. not a list")])
    }
}
