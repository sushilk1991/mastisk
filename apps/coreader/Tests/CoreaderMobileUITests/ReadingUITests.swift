import XCTest

// Reading in the Mastisk screens, against a throwaway Mastisk: Today's linked threads, article
// links both ways, the in-app browser, thread drafts and a new Ask thread. Needs COREADER_LIBRARY
// and COREADER_MASTISK_URL; UITEST_SHOTS=<folder> saves a screenshot at each step.

final class ReadingUITests: XCTestCase {
    private let env = ProcessInfo.processInfo.environment
    private var app: XCUIApplication!
    private var wide: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    override func setUpWithError() throws { continueAfterFailure = false }

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }

    private func shot(_ name: String) {
        guard let folder = env["UITEST_SHOTS"], !folder.isEmpty else { return }
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(folder)/\(name)-\(wide ? "ipad" : "iphone").png"))
    }

    private func launch(route: String) throws {
        guard let library = env["COREADER_LIBRARY"], let mastisk = env["COREADER_MASTISK_URL"], !library.isEmpty, !mastisk.isEmpty else {
            throw XCTSkip("COREADER_LIBRARY and COREADER_MASTISK_URL are not set")
        }
        let app = XCUIApplication()
        app.launchEnvironment["COREADER_LIBRARY"] = library
        app.launchEnvironment["COREADER_MASTISK_URL"] = mastisk
        app.launchEnvironment["COREADER_DEBUG_ROUTE"] = route
        app.launch()
        self.app = app
    }

    /// Scrolls until `target` can be hit (clear of the tab bar on the phone).
    private func scrollTo(_ target: XCUIElement, in scroll: XCUIElement, limit: Int = 14) {
        for _ in 0..<limit where !(target.exists && target.isHittable && target.frame.maxY < app.frame.maxY - 110) { scroll.swipeUp() }
    }

    func testDigestThreadAndLinkOpenPages() throws {
        try launch(route: "hub.today")
        let link = element("digest-link")
        let list = element("today-list")
        XCTAssertTrue(list.waitForExistence(timeout: 40))
        scrollTo(link, in: list, limit: 25)
        XCTAssertTrue(link.exists, "Today shows no thread links")
        shot("today-threads")
        let name = link.label
        link.tap()
        let title = element("article-title")
        XCTAssertTrue(title.waitForExistence(timeout: 20), "the linked page did not open")
        XCTAssertTrue(title.label.contains(name.prefix(12)) || title.label.lowercased().contains(name.lowercased().prefix(12)), "opened \(title.label), not \(name)")
        shot("today-link-opened")
        app.navigationBars.buttons.firstMatch.tap()
        let thread = element("digest-thread")
        XCTAssertTrue(thread.waitForExistence(timeout: 10))
        scrollTo(thread, in: list)
        thread.tap()
        XCTAssertTrue(element("article-title").waitForExistence(timeout: 20), "the thread title did not open its page")
    }

    func testArticleLinksOpenInApp() throws {
        try launch(route: "hub.article:datasette-news-yaml-preview")
        XCTAssertTrue(element("article-title").waitForExistence(timeout: 30))
        let scroll = app.scrollViews.firstMatch
        // A wiki link in the text.
        let inline = app.links.firstMatch
        scrollTo(inline, in: scroll, limit: 20)
        XCTAssertTrue(inline.exists, "no link in the text")
        shot("article-links")
        let before = element("article-title").label
        inline.tap()
        XCTAssertTrue(element("article-title").waitForExistence(timeout: 20))
        XCTAssertNotEqual(element("article-title").label, before, "tapping \(inline.label) did not open a page")
        shot("article-link-opened")
    }

    func testBacklinksAreTappableBothWays() throws {
        try launch(route: "hub.article:Multi-model communication")
        XCTAssertTrue(element("article-title").waitForExistence(timeout: 30))
        let scroll = app.scrollViews.firstMatch
        let heading = app.staticTexts["Linked from"]
        scrollTo(heading, in: scroll, limit: 30)
        XCTAssertTrue(heading.exists, "no Linked from section")
        scroll.swipeUp()
        shot("article-backlinks")
        // The first row under the heading.
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Tandem' OR label CONTAINS 'Gemini' OR label CONTAINS 'ANIS'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        XCTAssertTrue(element("article-title").waitForExistence(timeout: 20))
        shot("article-backlink-opened")
    }

    func testWebLinkOpensInAppBrowser() throws {
        try launch(route: "hub.article:datasette-news-yaml-preview")
        XCTAssertTrue(element("article-title").waitForExistence(timeout: 30))
        let scroll = app.scrollViews.firstMatch
        let sources = app.buttons.matching(NSPredicate(format: "label CONTAINS 'datasette' OR label CONTAINS 'news.yaml'")).firstMatch
        scrollTo(sources, in: scroll, limit: 30)
        shot("article-sources")
        XCTAssertTrue(sources.exists, "no source row")
        sources.tap()
        // The system browser sheet shows its own Done button and address.
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 15) || app.otherElements["TopBrowserBar"].waitForExistence(timeout: 5), "no in-app browser")
        shot("article-web-sheet")
    }

    func testWriteAThreadFromAnArticle() throws {
        try launch(route: "hub.article:Multi-model communication")
        XCTAssertTrue(element("article-title").waitForExistence(timeout: 30))
        element("article-menu").tap()
        shot("article-menu")
        app.buttons["Write a thread"].tap()
        // The throwaway daemon has no scheduler, so the draft stays in "writing".
        XCTAssertTrue(element("thread-writing").waitForExistence(timeout: 20), "the draft did not start")
        shot("thread-writing")
    }

    /// A finished draft from the server's own data: posts as cards, copy one, copy all.
    func testAFinishedThreadCanBeCopied() throws {
        try launch(route: "hub.today")
        XCTAssertTrue(element("today-list").waitForExistence(timeout: 40))
        if wide { app.staticTexts["Threads"].firstMatch.tap() } else {
            app.tabBars.buttons["More"].tap()
            element("more-threads").tap()
        }
        let done = app.buttons.matching(NSPredicate(format: "label CONTAINS 'posts'")).firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 20), "no finished thread listed")
        done.tap()
        XCTAssertTrue(element("thread-copy").waitForExistence(timeout: 20))
        shot("thread-done")
        element("thread-copy").tap()
        shot("thread-copied")
        XCTAssertTrue(element("thread-regenerate").exists && element("thread-copy-all").exists)
    }

    func testThreadsListIsUnderMore() throws {
        try launch(route: "hub.today")
        XCTAssertTrue(element("today-list").waitForExistence(timeout: 40))
        if wide {
            app.staticTexts["Threads"].firstMatch.tap()
        } else {
            app.tabBars.buttons["More"].tap()
            element("more-threads").tap()
        }
        XCTAssertTrue(element("thread-row").waitForExistence(timeout: 20) || element("new-thread").waitForExistence(timeout: 5))
        shot("threads-list")
    }

    func testNewAskThreadStarts() throws {
        try launch(route: "hub.ask")
        let new = app.buttons["New thread"].firstMatch
        XCTAssertTrue(new.waitForExistence(timeout: 40), "Ask has no New thread button")
        new.tap()
        shot("ask-new-thread")
        let field = app.textFields.firstMatch.exists ? app.textFields.firstMatch : app.textViews.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15), "no question field in the new thread")
    }
}
