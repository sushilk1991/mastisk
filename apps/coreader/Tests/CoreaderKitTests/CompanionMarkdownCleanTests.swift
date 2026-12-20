import Foundation
import Testing
@testable import CoreaderKit

/// What Mastisk text really looks like (summaries in HTML, captured notes, bodies with
/// markup): none of it may show as raw markup.
@Suite struct CompanionMarkdownCleanTests {
    @Test func summariesInHtmlReadAsPlainText() {
        #expect(MarkdownBlocks.plainText("<em>Rohan Padhye argues that CS conferences fail.</em>") == "Rohan Padhye argues that CS conferences fail.")
        #expect(MarkdownBlocks.plainText("a <strong>bold</strong> &amp; <code>&lt;system-reminder&gt;</code> <a href=\"https://x.test\">link</a>") == "a bold & <system-reminder> link")
        #expect(MarkdownBlocks.plainText("*Italic in markdown* and [[Page|page-id]]") == "Italic in markdown and Page")
        #expect(MarkdownBlocks.plainText("<p>One</p><p>Two</p>") == "One Two")
        #expect(MarkdownBlocks.plainText(String(repeating: "word ", count: 50), limit: 22) == "word word word word\u{2026}")
    }

    @Test func engineeringResidueIsHiddenFromReaders() {
        let text = "Commit 030d2bd set onboarding scans to weekly (`a1b2c3d4e5`).\nSee the fix in 9f8e7d6 and `~/Library/Mobile Documents/x/y.md` for more.\nConfidence: 0.45\nThe vault file lives at /Users/anvi/vault/a.md today.\n```\ngit show 030d2bd\n```\nA decade of deadbeef and 12345678 stays; so does cafe."
        #expect(HumanText.body(text).split(separator: "\n").map(String.init) == [
            "A commit set onboarding scans to weekly.",
            "See the fix in and a local file for more.",
            "The vault file lives at a local file today.",
            "```", "git show 030d2bd", "```",
            "A decade of deadbeef and 12345678 stays; so does cafe.",
        ])
        #expect(HumanText.title(fromID: "note-000043-verifier-gap-economics-for-autopilot-pr-") == "Verifier gap economics for autopilot pr")
        #expect(HumanText.title(fromID: "iPhone") == "iPhone" && HumanText.title(fromID: "Tool use") == "Tool use")
        #expect(MarkdownBlocks.inline("See [[prompt-caching]].") == "See [Prompt caching](/a/prompt-caching).")
    }

    /// Every way a wiki link is written in the real wiki: `[[label|id]]` (most), `[[id|Label]]`
    /// (a few), `[[Page]]`, and ids whose title is not what the id reads as.
    @Test func wikiLinksResolveBothOrdersAndCarryTheirName() {
        #expect(MarkdownBlocks.inline("[[AI evaluation|ai-evaluation]]") == "[AI evaluation](/a/ai-evaluation?title=AI%20evaluation)")
        #expect(MarkdownBlocks.inline("[[baked data pattern|baked-data-pattern]]") == "[baked data pattern](/a/baked-data-pattern?title=baked%20data%20pattern)")
        #expect(MarkdownBlocks.inline("[[guard-regret-guided-harness|GUARD]]") == "[GUARD](/a/guard-regret-guided-harness?title=GUARD)")
        #expect(MarkdownBlocks.inline("[[The delivered-file note|note-002901-delivered-file-conformance-for-media-gen]]")
                == "[The delivered-file note](/a/note-002901-delivered-file-conformance-for-media-gen?title=The%20delivered-file%20note)")
        #expect(MarkdownBlocks.inline("[[Claude Code]]") == "[Claude Code](/a/claude-code?title=Claude%20Code)")
        #expect(MarkdownBlocks.inline("[[OPQ|optimal-product-quantization]]") == "[OPQ](/a/optimal-product-quantization?title=OPQ)")
        // The label in the address survives the trip through LinkTarget, with its odd characters.
        let address = MarkdownCleaner.articleAddress(id: "a-b", title: "Q&A (draft) = 100%")
        #expect(LinkTarget.parse(address) == .article("a-b", title: "Q&A (draft) = 100%"))
    }

    @Test func aNoteListsThePagesItLinksTo() {
        let links = MarkdownBlocks.pageLinks(in: "See [[AI evaluation|ai-evaluation]], [the ledger](/a/ledger-1) and [[AI evaluation|ai-evaluation]] again; [web](https://x.test) is not a page.")
        #expect(links == [.init(id: "ai-evaluation", title: "AI evaluation"), .init(id: "ledger-1", title: "the ledger")])
        #expect(MarkdownBlocks.pageLinks(in: "no links").isEmpty)
    }

    @Test func aLinkWhoseIdIsMissingIsFoundByItsName() {
        func hit(_ kind: String, _ id: String, _ title: String) -> HubSearchResult {
            try! JSONDecoder().decode(HubSearchResult.self, from: Data(#"{"kind":"\#(kind)","id":"\#(id)","title":"\#(title)"}"#.utf8))
        }
        let hits = [hit("note", "12", "LLM cascade"), hit("article", "llm-cascades", "LLM cascades"), hit("article", "cascade-llm", "Cascade of LLMs")]
        #expect(HubRows.articleID(forLink: "llm cascades", in: hits) == "llm-cascades")
        #expect(HubRows.articleID(forLink: "LLM cascade", in: hits) == nil)
        #expect(HubRows.articleID(forLink: "Cascade of LLMs ", in: hits) == "cascade-llm")
    }

    @Test func frontMatterAndCommentsAreHidden() {
        let note = "---\nid: note-1\ntitle: A: B\ntags:\n  - x\n---\n\n# Title\n<!-- agent: skip -->\nText <!-- inline --> here.\n<!--\nmulti\nline\n-->\nEnd"
        #expect(MarkdownBlocks.parse(note) == [.heading(level: 1, text: "Title"), .paragraph("Text  here."), .paragraph("End")])
        // A leading rule that is not metadata stays a rule.
        #expect(MarkdownBlocks.parse("---\nNot metadata at all\n---\nAfter") == [.rule, .paragraph("Not metadata at all"), .rule, .paragraph("After")])
        #expect(MarkdownBlocks.parse("---\nonly one rule\nno close") == [.rule, .paragraph("only one rule no close")])
    }

    @Test func inlineHtmlBecomesReadableTextNeverTags() {
        let blocks = MarkdownBlocks.parse("<h2>Heading</h2><p>Para with<br>break and <span class=\"link\" data-target=\"mcp\">MCP</span>.</p><ul><li>one</li><li>two</li></ul><script>alert(1)</script>")
        #expect(blocks == [
            .heading(level: 2, text: "Heading"),
            .paragraph("Para with break and [MCP](/a/mcp?title=MCP)."),
            .listItem(marker: "•", text: "one", depth: 0),
            .listItem(marker: "•", text: "two", depth: 0),
        ])
        // `<slug>` in code is text; a comparison is not a tag; an autolink stays.
        #expect(MarkdownBlocks.parse("mount `~/skills/<slug>/SKILL.md` when a < b, see <https://example.com>") == [.paragraph("mount `~/skills/<slug>/SKILL.md` when a < b, see <https://example.com>")])
        // Code fences are not touched.
        #expect(MarkdownBlocks.parse("```html\n<p>kept</p>\n```") == [.code(language: "html", text: "<p>kept</p>")])
    }

    @Test func stackedDashLinesFromBrokenTablesNeverShow() {
        // A captured table with blank lines between its rows: one table, no `|---|` text.
        let captured = "## Excerpt\n\n| # | Publication | Title |\n\n|---|-------------|-------|\n\n| 1 | Latent.Space | Much ado |\n\n| 2 | Noahpinion | Roundup |\n\nAfter"
        #expect(MarkdownBlocks.parse(captured) == [
            .heading(level: 2, text: "Excerpt"),
            .table(header: ["#", "Publication", "Title"], rows: [["1", "Latent.Space", "Much ado"], ["2", "Noahpinion", "Roundup"]]),
            .paragraph("After"),
        ])
        // A separator with nothing to separate is dropped; a lone row is text.
        #expect(MarkdownBlocks.parse("Intro\n\n|---|---|\n\nOutro") == [.paragraph("Intro"), .paragraph("Outro")])
        #expect(MarkdownBlocks.parse("| a | b |") == [.paragraph("a \u{00B7} b")])
    }

    @Test func tablesCalloutsNestedListsTasksAndFigures() {
        let md = "| A | B |\n|:--|--:|\n| 1 | x \\| y |\n\nName | Value\n--- | ---\nk | v\n\n> [!warning] Careful\n> Mind the gap\n\n- top\n  - nested\n    continued here\n- [x] done\n- [ ] todo\n\n![A chart](https://example.com/c.png)"
        #expect(MarkdownBlocks.parse(md) == [
            .table(header: ["A", "B"], rows: [["1", "x | y"]]),
            .table(header: ["Name", "Value"], rows: [["k", "v"]]),
            .callout(kind: "warning", title: "Careful", text: "Mind the gap"),
            .listItem(marker: "•", text: "top", depth: 0),
            .listItem(marker: "•", text: "nested continued here", depth: 1),
            .listItem(marker: "\u{2611}", text: "done", depth: 0),
            .listItem(marker: "\u{2610}", text: "todo", depth: 0),
            .image(alt: "A chart", url: "https://example.com/c.png"),
        ])
    }

    @Test func mermaidFencesAreDiagramsUnlessTheyHoldProse() {
        #expect(MarkdownBlocks.parse("```mermaid\nflowchart LR\n  A --> B\n```") == [.diagram("flowchart LR\n  A --> B")])
        // The wiki has "mermaid" fences that hold an HTML paragraph.
        #expect(MarkdownBlocks.parse("```mermaid\n<p>Open R1 splits it into <em>three</em> stages.</p>\n```") == [.paragraph("Open R1 splits it into *three* stages.")])
        #expect(MarkdownBlocks.parse("~~~python\nprint(1)\n~~~") == [.code(language: "python", text: "print(1)")])
    }
}
