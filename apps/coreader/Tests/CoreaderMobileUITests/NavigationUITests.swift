import XCTest

// Links between pages, against a Mastisk. Opening a page from any link, row or card pushes it
// on the screen being read: the tab stays, Back returns to the page it came from at the
// same scroll place. Read-only: nothing here writes to the server.
//
//   COREADER_LIBRARY, COREADER_MASTISK_URL   as in CoreaderMobileUITests (both required)
//   UITEST_ARTICLE   id of an article that has Related or Linked-from pages (and body links for the body test)
//   UITEST_NOTE      id of a note that has linked pages
//   UITEST_SEARCH    a word that finds at least one wiki page
//   UITEST_SHOTS     folder to save a screenshot of each step into

final class NavigationUITests: XCTestCase {
    private let env = ProcessInfo.processInfo.environment
    private var app: XCUIApplication!
    private var wide: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    override func setUpWithError() throws { continueAfterFailure = false }

    @discardableResult
    private func launch(route: String, actions: String? = nil) throws -> XCUIApplication {
        guard let library = env["COREADER_LIBRARY"], let mastisk = env["COREADER_MASTISK_URL"], !library.isEmpty, !mastisk.isEmpty else {
            throw XCTSkip("COREADER_LIBRARY and COREADER_MASTISK_URL are not set")
        }
        let app = XCUIApplication()
        app.launchEnvironment["COREADER_LIBRARY"] = library
        app.launchEnvironment["COREADER_MASTISK_URL"] = mastisk
        app.launchEnvironment["COREADER_DEBUG_ROUTE"] = route
        if let actions { app.launchEnvironment["COREADER_DEBUG_ACTIONS"] = actions }
        app.launch()
        self.app = app
        return app
    }

    private func require(_ key: String) throws -> String {
        guard let value = env[key], !value.isEmpty else { throw XCTSkip("\(key) is not set") }
        return value
    }

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }

    private func shot(_ name: String) {
        guard let folder = env["UITEST_SHOTS"], !folder.isEmpty else { return }
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(folder)/\(name)-\(wide ? "ipad" : "iphone").png"))
    }

    private func title() -> String {
        let title = element("article-title")
        XCTAssertTrue(title.waitForExistence(timeout: 20), "no article is showing")
        return title.label
    }

    /// Waits for the page title to be something other than `old`.
    private func titleChanges(from old: String, timeout: TimeInterval = 20) -> String {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if element("article-not-found").exists { return element("article-title").label }
            let now = element("article-title")
            if now.exists, now.label != old { return now.label }
            _ = XCTWaiter.wait(for: [XCTestExpectation()], timeout: 0.25)
        }
        XCTFail("the page is still \(old)")
        return old
    }

    private func back() {
        // On iPad the first bar button is the sidebar's toggle, not Back.
        let named = app.navigationBars.buttons["BackButton"].firstMatch
        let button = named.exists ? named : app.navigationBars.buttons.element(boundBy: 0)
        XCTAssertTrue(button.waitForExistence(timeout: 5), "no Back button")
        button.tap()
    }

    /// Scrolls until `target` can be tapped.
    private func scroll(to target: XCUIElement, in limit: Int = 12) {
        var turns = 0
        while !(target.exists && target.isHittable) && turns < limit {
            app.swipeUp(velocity: .slow)
            turns += 1
        }
        XCTAssertTrue(target.exists && target.isHittable, "could not scroll to \(target)")
    }

    private var pageRow: XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier IN {'article-related-row', 'article-backlink-row'}")).firstMatch
    }

    // MARK: Tests

    /// A to B to C, then Back twice: A is back, at the scroll place it was left.
    func testChainOfLinkedPagesReturnsToTheSamePlace() throws {
        try launch(route: "hub.article:\(try require("UITEST_ARTICLE"))")
        let a = title()
        scroll(to: pageRow)
        let place = pageRow.frame.minY
        shot("a-scrolled")
        pageRow.tap()
        let b = titleChanges(from: a)
        XCTAssertNotEqual(b, a)
        shot("b")
        if !wide { XCTAssertTrue(app.tabBars.firstMatch.exists, "the tab bar went away") }
        scroll(to: pageRow)
        pageRow.tap()
        let c = titleChanges(from: b)
        shot("c")
        back()
        XCTAssertEqual(title(), b, "Back from \(c) did not return to \(b)")
        back()
        XCTAssertEqual(title(), a, "Back from \(b) did not return to \(a)")
        XCTAssertTrue(pageRow.waitForExistence(timeout: 5) && pageRow.isHittable, "the scroll place was lost")
        XCTAssertEqual(pageRow.frame.minY, place, accuracy: 3, "A is not where it was left")
        shot("a-back")
    }

    /// A link in the text opens that page on the stack; Back returns.
    func testALinkInTheTextOpensThePageAndBackReturns() throws {
        try launch(route: "hub.article:\(try require("UITEST_ARTICLE"))")
        let a = title()
        let link = app.links.firstMatch
        scroll(to: link, in: 6)
        link.tap()
        let b = titleChanges(from: a)
        XCTAssertFalse(app.webViews.firstMatch.exists, "a page link opened the browser")
        shot("body-link")
        back()
        XCTAssertEqual(title(), a)
    }

    /// A link to a page that is not written: the page says so quietly (no alert), and Back returns.
    func testALinkToAMissingPageSaysSoQuietly() throws {
        try launch(route: "hub.article:r4-no-such-page-anywhere")
        XCTAssertTrue(element("article-not-found").waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["Not in your wiki yet"].exists)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        XCTAssertEqual(element("article-title").label, "R4 no such page anywhere")
        shot("not-found")
    }

    /// Today, thread, page, Back: the tab never leaves Today (the sidebar keeps Today on iPad).
    func testATodayThreadOpensOnTodayAndBackReturnsToIt() throws {
        try launch(route: "hub.today")
        let thread = element("digest-thread")
        // The digest loads, and its threads are further down: wait for the screen, then scroll to them.
        _ = thread.waitForExistence(timeout: 15)
        scroll(to: thread, in: 14)
        thread.tap()
        _ = title()
        if !wide { XCTAssertTrue(app.tabBars.buttons["Today"].isSelected, "the tab changed") }
        shot("today-thread")
        back()
        scroll(to: thread, in: 3)
        shot("today-back")
        // The pages a thread links to open the same way.
        let link = element("digest-link")
        scroll(to: link, in: 4)
        link.tap()
        let opened = title()
        shot("today-link")
        back()
        XCTAssertTrue(element("digest-thread").waitForExistence(timeout: 10), "Back from \(opened) did not return to Today")
    }

    /// An old Ask thread: a source card opens its page on the Ask stack and Back returns to the thread.
    func testAnAskSourceOpensItsPageAndBackReturnsToTheThread() throws {
        try launch(route: "hub.ask")
        let thread = app.descendants(matching: .any).matching(identifier: "ask-thread-row").firstMatch
        guard thread.waitForExistence(timeout: 30) else { throw XCTSkip("the server has no Ask thread") }
        thread.tap()
        // Only a source that leads somewhere is a button (a profile or a task has no screen).
        let source = app.buttons.matching(identifier: "ask-source").firstMatch
        guard source.waitForExistence(timeout: 20) else { throw XCTSkip("that thread cites no source") }
        scroll(to: source, in: 6)
        shot("ask-thread")
        source.tap()
        XCTAssertTrue(element("article-title").waitForExistence(timeout: 20) || element("ask-about-note").waitForExistence(timeout: 5), "the source did not open")
        shot("ask-source")
        back()
        XCTAssertTrue(app.buttons.matching(identifier: "ask-source").firstMatch.waitForExistence(timeout: 10), "Back did not return to the thread")
    }

    /// A note is a page on the stack: its linked pages open on it and Back returns to the note.
    func testANoteOpensItsLinkedPagesAndBackReturnsToTheNote() throws {
        try launch(route: "section:notes:\(try require("UITEST_NOTE"))")
        XCTAssertTrue(element("ask-about-note").waitForExistence(timeout: 30), "the note did not open")
        let linked = element("note-linked-page")
        scroll(to: linked, in: 8)
        shot("note")
        linked.tap()
        _ = title()
        shot("note-linked-page")
        back()
        XCTAssertTrue(element("ask-about-note").waitForExistence(timeout: 5), "Back did not return to the note")
    }

    /// Search, open a page, Back: the search and its query are still there.
    func testSearchResultOpensOnTheSearchStack() throws {
        let term = try require("UITEST_SEARCH")
        try launch(route: "section:search:\(term)")
        let row = app.descendants(matching: .any).matching(identifier: "search-result").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30), "no search result")
        shot("search")
        var opened = false
        for index in 0..<8 where !opened {
            let candidate = app.descendants(matching: .any).matching(identifier: "search-result").element(boundBy: index)
            guard candidate.exists, candidate.isHittable else { continue }
            candidate.tap()
            if element("article-title").waitForExistence(timeout: 4) { opened = true } else if element("ask-about-note").exists { opened = true } else { back() }
        }
        XCTAssertTrue(opened, "no result opened a page")
        shot("search-opened")
        back()
        XCTAssertTrue(element("search-list").waitForExistence(timeout: 5), "Back did not return to the results")
        shot("search-back")
    }

    /// Graph: the card's Open pushes the page on the Graph stack; Back returns to the graph.
    func testGraphNodeOpensAPageAndBackReturnsToTheGraph() throws {
        try launch(route: "graph.focus:\(try require("UITEST_ARTICLE"))")
        let open = element("graph-open")
        XCTAssertTrue(open.waitForExistence(timeout: 60), "the graph showed no card for the page")
        shot("graph")
        open.tap()
        _ = title()
        shot("graph-opened")
        back()
        XCTAssertTrue(element("graph-open").waitForExistence(timeout: 10), "Back did not return to the graph")
    }

    /// A link followed while a book is open, with its Ask sheet over it (the one place a page
    /// would have opened behind a cover): the sheet and the book close and the page is on the stack.
    func testALinkFromTheAskSheetOverABookOpensThePage() throws {
        let book = try require("UITEST_BOOK")
        try launch(route: "read:\(book)", actions: "ask:\(book);follow:/a/\(try require("UITEST_ARTICLE"))")
        XCTAssertTrue(element("article-title").waitForExistence(timeout: 60), "the page did not open")
        XCTAssertFalse(element("reader-surface").exists, "the book is still open over the page")
        XCTAssertFalse(app.textFields["Ask something"].exists, "the Ask sheet is still up")
        shot("ask-sheet-link")
        back()
        XCTAssertTrue(app.navigationBars.firstMatch.waitForExistence(timeout: 5))
        shot("ask-sheet-link-back")
    }

    /// A [[wiki link]] in a Notebook note reads as its name, not as brackets.
    func testANotebookNoteShowsItsLinkAsAName() throws {
        let book = try require("UITEST_BOOK")
        try launch(route: "notebook", actions: "booknote:\(book)|See [[AI evaluation|ai-evaluation]] for the rest")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'See AI evaluation for the rest'")).firstMatch.waitForExistence(timeout: 30))
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '[['")).firstMatch.exists, "raw wiki brackets are showing")
        shot("notebook-link")
    }

    /// A note from the Notes list is a page on the stack: Back returns to the list.
    func testANoteFromTheNotesListOpensAndBackReturnsToTheList() throws {
        try launch(route: "hub.notes")
        let row = element("hub-note-row")
        XCTAssertTrue(row.waitForExistence(timeout: 30), "no notes were listed")
        XCTAssertFalse(row.label.isEmpty)
        row.tap()
        XCTAssertTrue(element("ask-about-note").waitForExistence(timeout: 20), "the note did not open")
        shot("notes-list-note")
        back()
        XCTAssertTrue(element("hub-note-row").waitForExistence(timeout: 10), "Back did not return to the list")
    }
}
