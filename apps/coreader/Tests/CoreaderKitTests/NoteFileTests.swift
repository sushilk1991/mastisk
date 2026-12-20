import Testing
@testable import CoreaderKit

@Suite struct NoteFileTests {
    @Test func frontMatterStaysAndTheBodyIsWhatFollows() {
        let file = NoteFile("---\nid: 1\ntags: [a]\n---\n\nHello\n\nWorld\n")
        #expect(file.frontMatter == "---\nid: 1\ntags: [a]\n---\n\n")
        #expect(file.body == "Hello\n\nWorld\n")
        #expect(file.joined(withBody: "Changed\n") == "---\nid: 1\ntags: [a]\n---\n\nChanged\n")
        // Unedited, it round-trips to the same file: the server compares the front matter.
        #expect(file.joined(withBody: file.body) == "---\nid: 1\ntags: [a]\n---\n\nHello\n\nWorld\n")
    }

    @Test func filesWithoutFrontMatterAreAllBody() {
        #expect(NoteFile("just text") == NoteFile("just text"))
        #expect(NoteFile("just text").frontMatter == "")
        #expect(NoteFile("just text").joined(withBody: "new") == "new")
        #expect(NoteFile("---\nnever closed\n").frontMatter == "")
        #expect(NoteFile("---\nonly: front\n---").joined(withBody: "x") == "---\nonly: front\n---\n\nx")
    }
}
