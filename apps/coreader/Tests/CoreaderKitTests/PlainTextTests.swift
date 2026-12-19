import Testing
@testable import CoreaderKit

@Suite struct PlainTextTests {
    @Test func decodesNamedAndNumericEntities() {
        #expect(PlainText.from("improving&#8212;every day") == "improving—every day")
        #expect(PlainText.from("improving&#x2014;every day") == "improving—every day")
        #expect(PlainText.from("Tom &amp; Jerry &mdash; &ldquo;hi&rdquo; &eacute;") == "Tom & Jerry — “hi” é")
        #expect(PlainText.from("a&nbsp;b") == "a b")
    }

    @Test func leavesWhatItDoesNotRecognise() {
        #expect(PlainText.from("AT&T &unknown; &#xZZ; &#99999999999; R&D") == "AT&T &unknown; &#xZZ; &#99999999999; R&D")
        #expect(PlainText.from("fish & chips; 2 < 3 and 4 > 1") == "fish & chips; 2 < 3 and 4 > 1")
    }

    @Test func turnsBlockTagsIntoParagraphs() {
        #expect(PlainText.from("<p>One.</p><p>Two <b>bold</b> and <i>italic</i>.</p>") == "One.\n\nTwo bold and italic.")
        #expect(PlainText.from("Line one<br/>Line two<BR>Line three") == "Line one\nLine two\nLine three")
        #expect(PlainText.from("<h2>Heading</h2>Text<div>More</div>") == "Heading\n\nText\n\nMore")
        #expect(PlainText.from("<ul><li>a</li><li>b</li></ul>") == "a\nb")
    }

    @Test func collapsesWhitespaceAndDropsNonText() {
        #expect(PlainText.from("<p>  Many \n\n   spaces\there  </p>\n\n\n<p>Next</p>") == "Many spaces here\n\nNext")
        #expect(PlainText.from("Keep<!-- hidden --> this<script>alert(1)</script><style>p{}</style>") == "Keep this")
        // Escaped markup is text, not a tag.
        #expect(PlainText.from("<p>Use &lt;p&gt; for paragraphs</p>") == "Use <p> for paragraphs")
        #expect(PlainText.from("<a href=\"x?a=1&amp;b=2\">link</a>") == "link")
        #expect(PlainText.from("") == "" && PlainText.from(" <p> </p> ") == "")
    }

    @Test func plainTextKeepsItsParagraphsAndIsStable() {
        let stored = "Tiny Changes\n\nNo matter your goals&#8212;every day."
        let once = PlainText.from(stored)
        #expect(once == "Tiny Changes\n\nNo matter your goals—every day.")
        #expect(PlainText.from(once) == once)
        #expect(PlainText.from("one\n\n\n\n two  \r\nthree") == "one\n\ntwo\nthree")
    }

    @Test func subtitleSplitsOffAndLeavesTheDescription() {
        let title = BookTitle("Atomic Habits: Tiny Changes, Remarkable Results")
        #expect(title.title == "Atomic Habits")
        #expect(title.subtitle == "Tiny Changes, Remarkable Results")
        #expect(title.droppingSubtitle("Tiny Changes, Remarkable Results No matter your goals") == "No matter your goals")
        #expect(title.droppingSubtitle("No matter your goals") == "No matter your goals")
        #expect(BookTitle("Dune").subtitle == nil)
        #expect(BookTitle("Dune").droppingSubtitle("A desert planet.") == "A desert planet.")
    }
}
