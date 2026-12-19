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

    @Test func oddInputDoesNotTrap() {
        #expect(MarkdownBlocks.parse("").isEmpty)
        #expect(MarkdownBlocks.parse("```\nnever closed") == [.code("never closed")])
        #expect(MarkdownBlocks.parse("####### seven") == [.paragraph("####### seven")])
        #expect(MarkdownBlocks.parse("#nospace") == [.paragraph("#nospace")])
        #expect(MarkdownBlocks.parse("a\r\n\r\nb") == [.paragraph("a"), .paragraph("b")])
        #expect(MarkdownBlocks.parse("1234. not a list") == [.paragraph("1234. not a list")])
    }
}
