import XCTest

// Ask on the phone and iPad: thread list, scoped threads and every "Ask about this" entry point,
// against a throwaway Mastisk that can really answer. Needs COREADER_LIBRARY, COREADER_MASTISK_URL
// and UITEST_BOOK_TITLE (part of the title of a book that has an Ask thread on the server).
// With UITEST_SHOTS=<folder> it saves a screenshot at each step.

final class AskUITests: XCTestCase {
    private let env = ProcessInfo.processInfo.environment
    private var app: XCUIApplication!
    private var wide: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    override func setUpWithError() throws { continueAfterFailure = false }

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func all(_ id: String) -> XCUIElementQuery { app.descendants(matching: .any).matching(identifier: id) }

    private func shot(_ name: String) {
        guard let folder = env["UITEST_SHOTS"], !folder.isEmpty else { return }
        let suffix = wide ? "ipad" : "iphone"
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(folder)/\(name)-\(suffix).png"))
    }

    private func launch(actions: String? = nil) throws {
        guard let library = env["COREADER_LIBRARY"], let mastisk = env["COREADER_MASTISK_URL"], !library.isEmpty, !mastisk.isEmpty else {
            throw XCTSkip("COREADER_LIBRARY and COREADER_MASTISK_URL are not set")
        }
        let app = XCUIApplication()
        app.launchEnvironment["COREADER_LIBRARY"] = library
        app.launchEnvironment["COREADER_MASTISK_URL"] = mastisk
        if let actions { app.launchEnvironment["COREADER_DEBUG_ACTIONS"] = actions }
        app.launch()
        self.app = app
    }

    /// Phone: the tab; iPad: the sidebar row. More-only sections open from More on the phone.
    private func go(_ section: String) {
        if wide {
            let row = element("sidebar-\(section.lowercased())")
            XCTAssertTrue(row.waitForExistence(timeout: 15), "sidebar has no \(section)")
            row.tap()
        } else if ["Library", "Today", "Ask"].contains(section) {
            let button = app.tabBars.buttons[section]
            XCTAssertTrue(button.waitForExistence(timeout: 15), "no \(section) tab")
            button.tap()
        } else {
            app.tabBars.buttons["More"].tap()
            let row = element("more-\(section.lowercased())")
            XCTAssertTrue(row.waitForExistence(timeout: 10), "More has no \(section)")
            row.tap()
        }
    }

    /// The first tap after a section switch can land during the transition: tap again once.
    private func tap(_ target: XCUIElement, until id: String, file: StaticString = #filePath, line: UInt = #line) {
        target.tap()
        if !element(id).waitForExistence(timeout: 5) { target.tap() }
        XCTAssertTrue(element(id).waitForExistence(timeout: 15), "\(id) did not appear", file: file, line: line)
    }

    private func requireChip(_ text: String? = nil, file: StaticString = #filePath, line: UInt = #line) {
        let chip = element("ask-scope-chip")
        if !chip.waitForExistence(timeout: 20) { shot("zz-no-chip") }
        XCTAssertTrue(chip.exists, "the thread shows no scope chip", file: file, line: line)
        if let text {
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch.exists, "the chip does not say '\(text)'", file: file, line: line)
        }
    }

    /// The newest 100 conversation ids Mastisk itself lists, read straight from its API.
    private func serverThreadIDs() throws -> Set<String> {
        let base = try XCTUnwrap(env["COREADER_MASTISK_URL"])
        let url = try XCTUnwrap(URL(string: base + "/api/ask/conversations?limit=100"))
        var ids: Set<String>?
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: URLRequest(url: url, timeoutInterval: 10)) { data, _, _ in
            if let data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let list = json["conversations"] as? [[String: Any]] { ids = Set(list.compactMap { $0["id"] as? String }) }
            done.signal()
        }.resume()
        XCTAssertEqual(done.wait(timeout: .now() + 15), .success)
        return try XCTUnwrap(ids, "could not read the conversation list from Mastisk")
    }

    func testThreadsAndEveryAskAboutThisEntryPoint() throws {
        let book = try XCTUnwrap(env["UITEST_BOOK_TITLE"], "UITEST_BOOK_TITLE is not set")
        try launch()

        // The list: history grouped by date, with scopes shown on the rows.
        go("Ask")
        XCTAssertTrue(all("ask-thread-row").firstMatch.waitForExistence(timeout: 60), "no threads listed")
        shot("01-list")

        // Search narrows it.
        let term = env["UITEST_SEARCH"] ?? "habits"
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5), "no search field")
        search.tap()
        search.typeText(term)
        XCTAssertTrue(all("ask-thread-row").firstMatch.waitForExistence(timeout: 5), "nothing matches '\(term)'")
        for index in 0..<all("ask-thread-row").count {
            XCTAssertTrue(all("ask-thread-row").element(boundBy: index).label.localizedCaseInsensitiveContains(term), "a row that does not match '\(term)' is listed")
        }
        shot("02-search")
        if app.buttons["Cancel"].exists { app.buttons["Cancel"].tap() }

        // A thread opens from its row.
        all("ask-thread-row").firstMatch.tap()
        XCTAssertTrue(element("ask-field").waitForExistence(timeout: 15), "the thread did not open")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Sources'")).firstMatch.waitForExistence(timeout: 15)
                      || element("ask-copy").waitForExistence(timeout: 5), "the thread shows no answer")
        shot("03-thread")

        // Book detail: Ask about this book shows its earlier thread and offers a new one.
        go("Library")
        let card = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'book-' AND label CONTAINS %@", book)).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20), "no book matching \(book)")
        tap(card, until: "ask-about-book")
        shot("04-book-detail")
        element("ask-about-book").tap()
        requireChip(book)
        XCTAssertTrue(element("ask-new-same-scope").waitForExistence(timeout: 20), "an earlier thread about the book was not offered a new one")
        shot("05-book-thread-earlier")
        element("ask-new-same-scope").tap()
        XCTAssertFalse(element("ask-new-same-scope").exists)
        XCTAssertTrue(element("ask-suggestion").waitForExistence(timeout: 5))
        shot("06-book-new-thread")

        // Ask with a suggestion: a pending state, then an answer with source cards.
        element("ask-suggestion").tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Reading'")).firstMatch.waitForExistence(timeout: 5), "no pending state")
        shot("07-pending")
        XCTAssertTrue(element("ask-copy").waitForExistence(timeout: 120), "no answer arrived")
        shot("08-answer")
        XCTAssertTrue(element("ask-source").exists, "the answer lists no source cards")

        // The chip can be cleared.
        element("ask-scope-clear").tap()
        XCTAssertFalse(element("ask-scope-chip").exists)

        // Today: the digest.
        go("Today")
        XCTAssertTrue(element("ask-about-digest").waitForExistence(timeout: 30), "Today has no Ask about this digest")
        shot("09-today")
        element("ask-about-digest").tap()
        requireChip("Digest")
        shot("10-digest-thread")

        // Articles: an article.
        go("Articles")
        XCTAssertTrue(all("article-row").firstMatch.waitForExistence(timeout: 30))
        tap(all("article-row").firstMatch, until: "ask-about-article")
        shot("11-article")
        element("ask-about-article").tap()
        requireChip()
        shot("12-article-thread")

        // Notes: a note from its detail sheet.
        go("Notes")
        XCTAssertTrue(all("hub-note-row").firstMatch.waitForExistence(timeout: 30))
        tap(all("hub-note-row").firstMatch, until: "ask-about-note")
        shot("13-note-sheet")
        element("ask-about-note").tap()
        requireChip()
        shot("14-note-thread")

        // Delete by swipe: remove the newest thread.
        go("Ask")
        // A thread opened from a note is still pushed over the list (phone and iPad portrait): go back to it.
        if !all("ask-thread-row").firstMatch.waitForExistence(timeout: 5) {
            // The back button is named for the screen it returns to; on iPad the first bar button is the sidebar's.
            let back = app.navigationBars.buttons["Ask"].exists ? app.navigationBars.buttons["Ask"] : app.navigationBars.buttons.firstMatch
            if back.exists { back.tap() } else { shot("zz-no-back") }
        }
        XCTAssertTrue(all("ask-thread-row").firstMatch.waitForExistence(timeout: 15), "the list is not back")
        let before = try serverThreadIDs()
        let row = all("ask-thread-row").firstMatch
        row.swipeLeft()
        shot("15-swipe-delete")
        app.buttons["Delete"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Delete"].firstMatch.waitForNonExistence(timeout: 10))
        // One id is gone (the 100 newest may now reach one older thread, so the sizes are not compared).
        XCTAssertEqual(before.subtracting(try serverThreadIDs()).count, 1, "Mastisk did not drop exactly the deleted thread")
    }

    /// A selection from the reader arrives as a quoted passage that goes with the next question.
    func testAskWithASelectionCarriesTheQuote() throws {
        let book = try XCTUnwrap(env["UITEST_BOOK_TITLE"], "UITEST_BOOK_TITLE is not set")
        try launch(actions: "ask:\(book)|Attention is all you need, said the authors.")
        XCTAssertTrue(element("ask-selection").waitForExistence(timeout: 30), "the selected passage is not shown")
        requireChip(book)
        shot("20-selection")
        element("ask-field").tap()
        element("ask-field").typeText("What does this passage claim?")
        element("ask-send").tap()
        XCTAssertTrue(element("ask-copy").waitForExistence(timeout: 120), "no answer arrived")
        XCTAssertFalse(element("ask-selection").exists, "the selection stayed after it was sent")
        shot("21-selection-answer")
    }
}
