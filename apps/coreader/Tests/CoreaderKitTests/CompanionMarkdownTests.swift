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
            .listItem(marker: "•", text: "first", depth: 0),
            .listItem(marker: "•", text: "second", depth: 0),
            .listItem(marker: "1.", text: "numbered", depth: 0),
            .rule,
            .quote("a quote continues"),
            .heading(level: 2, text: "More"),
            .code(language: nil, text: "let x = 1\n\nlet y = 2"),
            .paragraph("Done."),
        ])
    }

    @Test func wikiLinksShowTheirLabelAndOpenTheArticle() {
        // The label comes first, the article id second: `[[label|id]]`.
        #expect(MarkdownBlocks.inline("See [[Tool use]] and [[Tools|tool-use]].") == "See [Tool use](/a/tool-use) and [Tools](/a/tool-use?title=Tools).")
        #expect(MarkdownBlocks.inline("broken [[link") == "broken [[link")
        #expect(MarkdownBlocks.parse("About [[Prompt caching]]") == [.paragraph("About [Prompt caching](/a/prompt-caching)")])
        #expect(MarkdownBlocks.plainText("[[evidence-gated review|evidence-gated-review-authority]] holds") == "evidence-gated review holds")
        #expect(LinkTarget.parse("/a/tool-use") == .article("tool-use"))
    }

    @Test func bareAddressesBecomeLinks() {
        let deep = "coreader://open?book=deep-work&a=0a1b2c3d4e5f"
        #expect(MarkdownBlocks.inline("See \(deep) now.") == "See [Open in Coreader](\(deep)) now.")
        #expect(MarkdownBlocks.inline("Read https://example.com/a_b?x=1, then stop.") == "Read [https://example.com/a\\_b?x=1](https://example.com/a_b?x=1), then stop.")
        #expect(MarkdownBlocks.inline("(see https://example.com/page).") == "(see [https://example.com/page](https://example.com/page)).")
        #expect(MarkdownBlocks.inline("https://en.wikipedia.org/wiki/Foo_(bar)") == "[https://en.wikipedia.org/wiki/Foo\\_(bar)](https://en.wikipedia.org/wiki/Foo_%28bar%29)")
        // Already links, and code, stay as written.
        for kept in ["[a](https://example.com)", "[https://example.com](https://example.com)", "<https://example.com>", "`not an address`", "`see https://example.com`", "`let x = 1`", "`coreader://`", "[see https://example.com](https://example.com)", "https://"] {
            #expect(MarkdownBlocks.inline(kept) == kept)
        }
    }

    @Test func aCodeSpanThatIsOneAddressBecomesALink() throws {
        let deep = "coreader://open?book=deep-work&a=0a1b2c3d4e5f"
        #expect(MarkdownBlocks.inline("Open `\(deep)` for the passage.") == "Open [Open in Coreader](\(deep)) for the passage.")
        #expect(MarkdownBlocks.inline("`https://example.com/x`") == "[https://example.com/x](https://example.com/x)")
        #expect(MarkdownBlocks.inline("`mailto:a@b.c` and `\(deep)`, `code`") == "`mailto:a@b.c` and [Open in Coreader](\(deep)), `code`")
        // A CFI carries brackets, which would end a Markdown link early.
        let cfi = "coreader://open?book=b&cfi=epubcfi(/6/4[ch1]!/4/2)"
        let text = MarkdownBlocks.inline("`\(cfi)`")
        let attributed = try AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        let url = try #require(attributed.runs.compactMap(\.link).first)
        guard case .book(let target)? = LinkTarget.parse(url.absoluteString), case .location(_, let locator)? = DeepLink(url: target) else { Issue.record("not a book link: \(url)"); return }
        #expect(locator.cfi == "epubcfi(/6/4[ch1]!/4/2)")
    }

    @Test func wholeAnswersAreAutolinkedOutsideFences() {
        let deep = "coreader://open?book=b&a=0a1b2c3d4e5f"
        let answer = "See `\(deep)`.\n```\n`\(deep)`\n```\nBare \(deep)"
        #expect(MarkdownBlocks.autolinkedMarkdown(answer) == "See [Open in Coreader](\(deep)).\n```\n`\(deep)`\n```\nBare [Open in Coreader](\(deep))")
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
        #expect(MarkdownBlocks.parse("```\nnever closed") == [.code(language: nil, text: "never closed")])
        #expect(MarkdownBlocks.parse("####### seven") == [.paragraph("####### seven")])
        #expect(MarkdownBlocks.parse("#nospace") == [.paragraph("#nospace")])
        #expect(MarkdownBlocks.parse("a\r\n\r\nb") == [.paragraph("a"), .paragraph("b")])
        #expect(MarkdownBlocks.parse("1234. not a list") == [.paragraph("1234. not a list")])
    }

    @Test func citationsLinkToTheSourceTheyNameAndUnknownOnesAreDropped() {
        let book = URL(string: "coreader://open?book=B&a=1")!
        let sources = [
            AskSource(id: "B", title: "Atomic Habits", kind: "Book note", target: .book(book), number: 7),
            AskSource(id: "B", title: "Atomic Habits", kind: "Book note", target: .article("a b"), number: 8),
            AskSource(id: "x", title: "Loose", kind: "Source", target: nil, number: 9),
        ]
        #expect(MarkdownBlocks.citing("It was 2002 [S7].", sources: sources) == "It was 2002 [\\[7\\]](coreader://open?book=B&a=1).")
        #expect(MarkdownBlocks.citing("Two [S7, S8] and [S9][S3] end [S3].", sources: sources)
                == "Two [\\[7\\]](coreader://open?book=B&a=1)[\\[8\\]](/a/a%20b) and \\[9\\] end.")
        #expect(MarkdownBlocks.citing("Code `[S7]` stays\n```\n[S7]\n```", sources: sources) == "Code `[S7]` stays\n```\n[S7]\n```")
        #expect(MarkdownBlocks.citing("No sources [S1].", sources: []) == "No sources.")
        // The link survives the autolinker that runs when the answer is split into blocks.
        #expect(MarkdownBlocks.parse(MarkdownBlocks.citing("A [S7].", sources: sources)) == [.paragraph("A [\\[7\\]](coreader://open?book=B&a=1).")])
    }

    @Test func answerSourcesKeepTheirNumbers() throws {
        let json = #"{"answer": "x [S3] [S7]", "sources": [{"ref": "S3", "id": "B", "kind": "coreader", "title": "Book", "href": "coreader://open?book=B&a=1"}, {"ref": "S7", "id": "B", "kind": "coreader", "title": "Book", "href": "coreader://open?book=B&a=2"}]}"#
        let answer = try JSONDecoder().decode(HubAnswer.self, from: Data(json.utf8))
        #expect(answer.citedSources.map(\.number) == [3, 7])
    }
}
