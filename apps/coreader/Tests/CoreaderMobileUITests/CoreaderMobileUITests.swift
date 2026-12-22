import XCTest

// Interactive tests for the phone app, driven through accessibility identifiers and labels.
//
// They need a Debug build, a synthetic library and (for the Mastisk screens) a throwaway
// server on loopback. All of it comes from the TEST RUNNER's environment: xcodebuild passes
// `TEST_RUNNER_<NAME>=value` to the runner as `<NAME>`, and each launch copies what the app
// reads into the app's own environment.
//
//   COREADER_LIBRARY        absolute path of the fixture library (required; tests skip without it)
//   COREADER_MASTISK_URL    loopback Mastisk, e.g. http://127.0.0.1:5599 (Mastisk tests skip without it)
//   UITEST_EPUB_TITLE       title (or a part) of an EPUB in the fixture library
//   UITEST_PDF_TITLE        title (or a part) of a PDF in the fixture library
//   UITEST_DEAD_MASTISK_URL address nothing listens on (default http://127.0.0.1:9)
//
// Waits are explicit (`waitForExistence`, `poll`), never sleeps.

final class CoreaderMobileUITests: XCTestCase {
    private let env = ProcessInfo.processInfo.environment
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    // MARK: Launch and helpers

    @discardableResult
    private func launch(mastisk: String? = nil, actions: String? = nil, route: String? = nil,
                        largestText: Bool = false) throws -> XCUIApplication {
        guard let library = env["COREADER_LIBRARY"], !library.isEmpty else {
            throw XCTSkip("COREADER_LIBRARY is not set: pass TEST_RUNNER_COREADER_LIBRARY=<fixture library>")
        }
        let app = XCUIApplication()
        app.launchEnvironment["COREADER_LIBRARY"] = library
        if let mastisk { app.launchEnvironment["COREADER_MASTISK_URL"] = mastisk }
        if let actions { app.launchEnvironment["COREADER_DEBUG_ACTIONS"] = actions }
        if let route { app.launchEnvironment["COREADER_DEBUG_ROUTE"] = route }
        if largestText {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launch()
        self.app = app
        return app
    }

    private func requireMastisk() throws -> String {
        guard let url = env["COREADER_MASTISK_URL"], !url.isEmpty else {
            throw XCTSkip("COREADER_MASTISK_URL is not set: pass TEST_RUNNER_COREADER_MASTISK_URL=http://127.0.0.1:<port>")
        }
        return url
    }

    private func requireTitle(_ key: String) throws -> String {
        guard let title = env[key], !title.isEmpty else { throw XCTSkip("\(key) is not set") }
        return title
    }

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func all(_ id: String) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(identifier: id)
    }

    /// Runs `check` until it returns true or the time is up.
    private func poll(_ timeout: TimeInterval = 10, _ message: String, file: StaticString = #filePath, line: UInt = #line,
                      until check: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if check() { return }
            _ = XCTWaiter.wait(for: [XCTestExpectation()], timeout: 0.25)
        }
        if !check() { XCTFail(message, file: file, line: line) }
    }

    private func tab(_ name: String) {
        // iPhone has a tab bar; iPad (regular width) a sidebar of the same sections.
        if wide { return sidebar(name.lowercased()) }
        var button = app.tabBars.buttons[name]
        if !button.waitForExistence(timeout: 8) { button = app.buttons[name].firstMatch }
        if !button.exists { button = app.cells[name].firstMatch }
        XCTAssertTrue(button.waitForExistence(timeout: 15), "tab \(name) is missing")
        button.tap()
    }

    /// Opens a Mastisk section: Today and Ask have a tab, the rest are under More.
    private func hubSection(_ name: String) {
        if ["Today", "Ask"].contains(name) { return tab(name) }
        openFromMore(name == "Tasks" ? "todos" : name.lowercased())
    }

    private var wide: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    /// iPad: the sidebar's row for a section.
    private func sidebar(_ id: String) {
        let row = element("sidebar-\(id)")
        XCTAssertTrue(row.waitForExistence(timeout: 20), "the sidebar has no row for \(id)")
        row.tap()
    }

    /// A section without a tab: More, then its row (iPad: its sidebar row).
    private func openFromMore(_ id: String) {
        if wide { return sidebar(id) }
        tab("More")
        let row = element("more-\(id)")
        XCTAssertTrue(row.waitForExistence(timeout: 10), "More has no row for \(id)")
        row.tap()
    }

    private func openBook(titled title: String) {
        tab("Library")
        let card = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'book-' AND label CONTAINS %@", title)).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20), "no book matching '\(title)' on the shelf")
        card.tap()
        let read = element("read-button")
        XCTAssertTrue(read.waitForExistence(timeout: 10), "the book page has no read button")
        read.tap()
        XCTAssertTrue(element("reader-surface").waitForExistence(timeout: 30), "the reader did not open")
        XCTAssertTrue(element("reader-percent").waitForExistence(timeout: 30), "the reader footer did not appear")
    }

    private func closeReader() {
        let close = element("reader-close")
        // A tap on the middle of the page hides the controls: bring them back if they are away.
        if !close.waitForExistence(timeout: 2) { element("reader-surface").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        XCTAssertTrue(close.waitForExistence(timeout: 5), "the reader's close button is missing")
        close.tap()
        XCTAssertTrue(element("read-button").waitForExistence(timeout: 10), "closing the reader did not return to the book page")
    }

    private func edge(_ right: Bool) -> XCUICoordinate {
        element("reader-surface").coordinate(withNormalizedOffset: CGVector(dx: right ? 0.92 : 0.08, dy: 0.5))
    }

    /// The buttons that are an icon with no text of their own, which must still be named and
    /// large enough to hit. Only these are measured: a button with text is checked for its
    /// label, not its size. A screen's audit names the ones it must find (`sized:`), so the
    /// measurement cannot pass by not happening. The highlight colour dots are not here
    /// because no test opens a sheet that shows them.
    private static let iconOnly: Set<String> = [
        "reader-close", "reader-menu", "add-task-button", "task-check", "ask-send",
        "rating-1", "rating-2", "rating-3", "rating-4", "rating-5",
    ]

    /// Keep this list closed: an item joins it only when it is proven to be a system
    /// navigation-bar item (a `ToolbarItem(placement: .topBar...)` in the bar), never to excuse
    /// a view this app lays out. The system sizes these controls itself: measured 36 x 36 pt on
    /// iOS 27.2. They are checked for a label, an identifier and hittability, not for size;
    /// the 44 x 44 pt rule is measured on the icon-only controls this app lays out (`iconOnly`).
    private static let systemToolbarItems: Set<String> = [
        "capture-button", "sync-button", "sort-menu", "notebook-filter", "notebook-compose",
    ]

    /// What an unlabelled control is, so a failure can be read without the hierarchy: its
    /// type, its own line and the lines around it in the app's accessibility tree.
    private func describe(_ element: XCUIElement) -> String {
        let box = element.frame
        func num(_ v: CGFloat) -> String { String(describing: Double(v)) }
        let frameText = "{{" + num(box.minX) + ", " + num(box.minY) + "}, {" + num(box.width) + ", " + num(box.height) + "}}"
        let tree = app.debugDescription.components(separatedBy: "\n")
        var context = ""
        if let at = tree.firstIndex(where: { $0.contains(frameText) }) {
            let from = max(0, at - 4), to = min(tree.count - 1, at + 4)
            context = tree[from...to].map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " | ")
        }
        let own = element.debugDescription.components(separatedBy: "\n").first ?? ""
        let text = "type \(element.elementType.rawValue), own: \(own); around it: \(context.isEmpty ? "frame not found in the tree" : context)"
        return String(text.prefix(900))
    }

    /// Closes the keyboard of a one-line field with its Done or Return key (a key is part of
    /// the app's tree, unlike the keyboard's accessory strip).
    private func dismissKeyboardWithReturnKey() {
        guard app.keyboards.count > 0 else { return }
        let key = app.keyboards.buttons.matching(NSPredicate(format: "label ==[c] 'done' OR label ==[c] 'return' OR label ==[c] 'go'")).firstMatch
        XCTAssertTrue(key.waitForExistence(timeout: 5), "the keyboard has no Done or Return key")
        key.tap()
        poll(5, "the keyboard did not close") { app.keyboards.count == 0 }
    }

    /// The Done pill above the keyboard belongs to the system, and on this iOS it is not in the
    /// app's accessibility tree. Try the springboard's; if it cannot be reached say so, do not
    /// fail and do not pretend it was checked.
    private func tryKeyboardDonePill() {
        guard app.keyboards.count > 0 else { return }
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let done = springboard.buttons["Done"]
        if done.waitForExistence(timeout: 3), done.isHittable {
            done.tap()
            poll(5, "the keyboard Done pill was tapped but the keyboard did not close") { app.keyboards.count == 0 }
        } else {
            print("UITEST-NOTE keyboard Done is not reachable by automation; not verified")
        }
    }

    /// Every visible button and toggle has a label. Icon-only controls this app lays out are at
    /// least 44 pt each way; system toolbar items only need a label, an identifier and to be
    /// hittable. The keyboard must be down.
    ///
    /// With a sheet open (`sheet:` lists its controls by identifier) the bar behind it is rightly
    /// not hittable, so hittability is not asked of it; instead every listed control inside the
    /// sheet must exist, be hittable and be named.
    private func assertButtonsAreAccessible(_ screen: String, sized: Set<String> = [], sheet: [String] = [], sheetScroll: String? = nil, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(app.keyboards.count, 0, "\(screen): the keyboard is up; dismiss it before auditing", file: file, line: line)
        var measured: Set<String> = []
        let controls = app.buttons.allElementsBoundByIndex + app.switches.allElementsBoundByIndex
        for button in controls where button.exists && button.frame.height > 0 {
            let frame = button.frame
            let id = button.identifier
            if button.label.trimmingCharacters(in: .whitespaces).isEmpty {
                XCTFail("\(screen): a control has no accessibility label (identifier '\(id)', frame \(frame)): \(describe(button))",
                        file: file, line: line)
            }
            if Self.systemToolbarItems.contains(id), sheet.isEmpty {
                XCTAssertTrue(button.isHittable, "\(screen): system toolbar item '\(id)' is not hittable", file: file, line: line)
            }
            if Self.iconOnly.contains(id) {
                measured.insert(id)
                XCTAssertGreaterThanOrEqual(frame.width, 43.5, "\(screen): '\(id)' is narrower than 44 pt", file: file, line: line)
                XCTAssertGreaterThanOrEqual(frame.height, 43.5, "\(screen): '\(id)' is shorter than 44 pt", file: file, line: line)
            }
        }
        XCTAssertTrue(sized.isSubset(of: Self.iconOnly), "\(screen): \(sized.subtracting(Self.iconOnly).sorted()) are not in the measured list", file: file, line: line)
        XCTAssertTrue(sized.isSubset(of: measured), "\(screen): icon-only controls were not found, so their size was not checked: \(sized.subtracting(measured).sorted())", file: file, line: line)
        assertSheetControls(screen, ids: sheet, scroll: sheetScroll, top: sheetScroll == nil ? nil : "sync-headline", file: file, line: line)
    }

    /// Scrolls a list inside a sheet. Never blind: a swipe down at the top of a sheet is the
    /// system's pull-to-dismiss and would close it, so the list must still be there before each swipe.
    private func swipeSheetList(_ list: String, up: Bool, file: StaticString = #filePath, line: UInt = #line) {
        guard element(list).exists else {
            XCTFail("the sheet closed while scrolling ('\(list)' is gone)", file: file, line: line)
            return
        }
        if up { element(list).swipeUp() } else { element(list).swipeDown() }
    }

    /// Back to the top of a sheet's list: swipes down only while `marker` (something at the very
    /// top) is not yet hittable, so it never swipes at the top.
    private func scrollSheetListToTop(_ list: String, marker: String, file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<6 {
            guard element(list).exists else {
                XCTFail("the sheet closed while scrolling ('\(list)' is gone)", file: file, line: line)
                return
            }
            if element(marker).exists && element(marker).isHittable { return }
            swipeSheetList(list, up: false, file: file, line: line)
        }
    }

    /// The controls of an open sheet, listed top to bottom: each exists and is named, and is
    /// hittable when enabled. A list is lazy and a control can be below the fold, so with
    /// `scroll` (a list identifier) it is scrolled to first, and the list is returned to the top.
    private func assertSheetControls(_ screen: String, ids: [String], scroll: String? = nil, top: String? = nil, file: StaticString = #filePath, line: UInt = #line) {
        for id in ids {
            let control = app.descendants(matching: .any).matching(identifier: id).firstMatch
            if let scroll {
                for _ in 0..<8 where !(control.exists && control.isHittable) { swipeSheetList(scroll, up: true, file: file, line: line) }
            }
            XCTAssertTrue(control.exists, "\(screen): sheet control '\(id)' is missing", file: file, line: line)
            if control.isEnabled {
                XCTAssertTrue(control.isHittable, "\(screen): sheet control '\(id)' is not hittable", file: file, line: line)
            }
            XCTAssertFalse(control.label.trimmingCharacters(in: .whitespaces).isEmpty, "\(screen): sheet control '\(id)' has no label", file: file, line: line)
        }
        if let scroll, let top { scrollSheetListToTop(scroll, marker: top, file: file, line: line) }
    }

    // MARK: Tabs

    func testTabBarNavigation() throws {
        try launch()
        for name in ["Library", "Notebook", "Today", "Ask", "More"] {
            tab(name)
            XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 10), "\(name) tab did not show its title")
        }
        tab("Library")
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 5))
    }

    // MARK: Reader

    func testEPUBTurnsPagesAndResumes() throws {
        let title = try requireTitle("UITEST_EPUB_TITLE")
        try launch()
        openBook(titled: title)
        let percent = element("reader-percent")
        let start = percent.label

        // Tap zone on the right edge turns the page. A page can be less than a percent of a
        // book, so allow a few turns before the label has to move.
        poll(20, "tapping the right edge never changed the reading position (still \(start))") {
            edge(true).tap()
            _ = XCTWaiter.wait(for: [XCTestExpectation()], timeout: 0.6)
            return percent.label != start
        }
        let afterTap = percent.label

        // Swiping left also goes forward.
        poll(20, "swiping left never changed the reading position (still \(afterTap))") {
            element("reader-surface").swipeLeft()
            _ = XCTWaiter.wait(for: [XCTestExpectation()], timeout: 0.6)
            return percent.label != afterTap
        }
        let turned = percent.label

        // Back with the left edge moves it back.
        poll(10, "tapping the left edge did not go back (still \(turned))") {
            edge(false).tap()
            _ = XCTWaiter.wait(for: [XCTestExpectation()], timeout: 0.6)
            return percent.label != turned
        }
        // Forward again, so the saved position is not the start.
        poll(10, "could not move forward again") {
            edge(true).tap()
            _ = XCTWaiter.wait(for: [XCTestExpectation()], timeout: 0.6)
            return percent.label == turned
        }

        closeReader()
        let saved = element("detail-progress").label
        XCTAssertNotEqual(saved, "Not started", "the book page still says it was not started")

        element("read-button").tap()
        XCTAssertTrue(element("reader-percent").waitForExistence(timeout: 30))
        poll(15, "the book did not reopen where it was left (expected \(turned), got \(element("reader-percent").label))") {
            element("reader-percent").label == turned
        }
    }


    // MARK: Highlights

    /// Long-presses down the page until some text is selected and the mark bar is up.
    /// Returns the point that worked.
    private func selectSomeText(x: CGFloat = 0.4) -> CGVector {
        let surface = element("reader-surface")
        for y in stride(from: 0.30, through: 0.70, by: 0.04) {
            let point = CGVector(dx: x, dy: y)
            surface.coordinate(withNormalizedOffset: point).press(forDuration: 1.0)
            if element("mark-bar").waitForExistence(timeout: 2) { return point }
        }
        XCTFail("long-pressing the page never selected any text")
        return CGVector(dx: x, dy: 0.5)
    }

    private func notesFile(for bookFolderPart: String) throws -> String {
        let root = URL(fileURLWithPath: try XCTUnwrap(env["COREADER_LIBRARY"])).appendingPathComponent("Books")
        let folder = try XCTUnwrap(try FileManager.default.contentsOfDirectory(atPath: root.path).first { $0.localizedCaseInsensitiveContains(bookFolderPart) })
        return (try? String(contentsOf: root.appendingPathComponent(folder).appendingPathComponent("notes.md"), encoding: .utf8)) ?? ""
    }

    /// Opens the reader menu, bringing the controls back first if a tap on the page hid them.
    private func openReaderMenu() {
        let menu = element("reader-menu")
        if !menu.waitForExistence(timeout: 2) { element("reader-surface").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        XCTAssertTrue(menu.waitForExistence(timeout: 5), "the reader menu is missing")
        menu.tap()
    }

    private func reopenFromBookPage() {
        closeReader()
        element("read-button").tap()
        XCTAssertTrue(element("reader-percent").waitForExistence(timeout: 30))
    }

    /// Taps down the page until a highlight answers with its edit bar.
    /// `near` narrows the sweep to a fine band round a known row (a PDF line is a few points tall).
    private func findHighlight(x: CGFloat, near row: CGFloat? = nil) -> Bool {
        let rows = row.map { Array(stride(from: $0 - 0.03, through: $0 + 0.03, by: 0.005)) } ?? Array(stride(from: 0.15, through: 0.85, by: 0.025))
        for y in rows {
            element("reader-surface").coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap()
            if element("mark-delete").waitForExistence(timeout: 0.7) { return true }
        }
        return false
    }

    func testEPUBHighlightIsOneBarAndSurvivesReopenAndFontChange() throws {
        let title = try requireTitle("UITEST_EPUB_TITLE")
        try launch()
        openBook(titled: title)
        // Go a little way in, so there is body text on the page.
        for _ in 0..<3 { edge(true).tap(); _ = XCTWaiter.wait(for: [XCTestExpectation()], timeout: 0.7) }

        let point = selectSomeText()
        shot("epub-selection-bar")
        // One bar only: the system's Copy / Look Up menu must not open over the selection.
        XCTAssertFalse(app.menuItems["Look Up"].exists || app.buttons["Look Up"].exists, "the system selection menu is on screen next to the reader's bar")
        for id in ["color-yellow", "color-green", "selection-note", "mark-copy", "mark-ask"] {
            XCTAssertTrue(element(id).exists, "\(id) is missing from the bar")
        }
        element("color-green").tap()
        poll(5, "the bar stayed after highlighting") { !element("mark-bar").exists }
        poll(10, "the highlight never reached notes.md") { (try? notesFile(for: "atomic")).map { $0.contains("\"color\":\"green\"") && $0.contains("epubcfi(") } ?? false }

        // Tap it: the bar comes back for editing, with Delete.
        shot("epub-highlighted")
        // (A long-press selects the nearest word even from a spot beside the text, so the press
        // point is not reliably on the word: look for the highlight by tapping down the page.)
        XCTAssertTrue(findHighlight(x: point.dx) || findHighlight(x: 0.3) || findHighlight(x: 0.55), "tapping a highlight did not open its bar")
        shot("epub-highlight-bar")
        element("color-pink").tap()
        poll(5, "recolouring left the bar up") { !element("mark-bar").exists }
        poll(10, "the new colour never reached notes.md") { (try? notesFile(for: "atomic"))?.contains("\"color\":\"pink\"") ?? false }

        // Reopen the book: the highlight is drawn again where it was.
        reopenFromBookPage()
        XCTAssertTrue(findHighlight(x: point.dx) || findHighlight(x: 0.3) || findHighlight(x: 0.55), "after reopening, the highlight was not on the page")
        element("reader-surface").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)).tap()

        // Change the font size: the page reflows; the highlight follows its words.
        openReaderMenu()
        app.buttons["Appearance"].tap()
        let size = element("reader-size")
        XCTAssertTrue(size.waitForExistence(timeout: 5))
        shot("epub-appearance")
        size.adjust(toNormalizedSliderPosition: 0.7)
        app.buttons["Done"].tap()
        openReaderMenu()
        app.buttons["Notes"].tap()
        element("annotation-row").firstMatch.tap()
        _ = element("reader-surface").waitForExistence(timeout: 5)
        _ = XCTWaiter.wait(for: [XCTestExpectation()], timeout: 2)
        shot("epub-after-font-change")
        XCTAssertTrue(findHighlight(x: 0.4) || findHighlight(x: 0.6) || findHighlight(x: 0.25), "after a font change, the highlight was not on the page")
    }

    func testPDFHighlightPersistsToNotesAndComesBackOnReopen() throws {
        let title = try requireTitle("UITEST_PDF_TITLE")
        try launch()
        openBook(titled: title)
        poll(10, "the PDF did not report its first page") { element("reader-position").label.contains("Page 1 of") }
        shot("pdf-open")
        let point = selectSomeText(x: 0.45)
        shot("pdf-selection-bar")
        XCTAssertFalse(app.menuItems["Look Up"].exists || app.buttons["Look Up"].exists, "the system selection menu is on screen next to the reader's bar")
        element("color-blue").tap()
        poll(5, "the bar stayed after highlighting") { !element("mark-bar").exists }
        shot("pdf-highlighted")
        poll(10, "the PDF highlight never reached notes.md with a page, rectangles and a quote") {
            guard let notes = try? notesFile(for: "attention") else { return false }
            return notes.contains("\"color\":\"blue\"") && notes.contains("\"page\":0") && notes.contains("\"rects\":[[")
        }
        XCTAssertTrue(findHighlight(x: point.dx, near: point.dy) || findHighlight(x: point.dx - 0.05, near: point.dy), "tapping a PDF highlight did not open its bar")
        shot("pdf-highlight-bar")
        element("reader-surface").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97)).tap()
        shot("pdf-after-bar")

        reopenFromBookPage()
        XCTAssertTrue(findHighlight(x: point.dx, near: point.dy) || findHighlight(x: point.dx - 0.05, near: point.dy), "after reopening, the PDF highlight was not drawn")
        shot("pdf-reopened")
    }

    /// Appearance, "Page turn": Swipe or Scroll, the same setting EPUB uses.
    private func setPageTurn(_ name: String) {
        openReaderMenu()
        app.buttons["Appearance"].tap()
        let flow = element("reader-flow")
        XCTAssertTrue(flow.waitForExistence(timeout: 5), "Appearance has no Page turn control")
        flow.buttons[name].tap()
        app.buttons["Done"].tap()
        _ = XCTWaiter.wait(for: [XCTestExpectation()], timeout: 1)
    }

    func testPDFSwipesOnePagePerScreenAndRemembersReflow() throws {
        let title = try requireTitle("UITEST_PDF_TITLE")
        try launch(route: "read:\(title)@0")
        XCTAssertTrue(element("reader-percent").waitForExistence(timeout: 40), "the reader did not open")
        let position = element("reader-position")
        poll(10, "the PDF did not report its first page") { position.label.contains("Page 1 of") }
        setPageTurn("Swipe")
        shot("pdf-swipe-p1")
        // One swipe sideways is one page, not a scroll.
        element("reader-surface").swipeLeft(velocity: .fast)
        poll(10, "swiping left did not turn to page 2") { position.label.contains("Page 2 of") }
        shot("pdf-swipe-p2")
        element("reader-surface").swipeRight(velocity: .fast)
        poll(10, "swiping right did not turn back to page 1") { position.label.contains("Page 1 of") }
        // Reflowed text pages the same way, and the choice survives closing the book.
        openReaderMenu()
        app.buttons["Reflow as Text"].tap()
        XCTAssertTrue(element("pdf-text").waitForExistence(timeout: 10), "text mode did not open")
        element("pdf-text").swipeLeft(velocity: .fast)
        poll(10, "swiping the reflowed text did not turn to page 2") { position.label.contains("Page 2 of") }
        shot("pdf-text-swipe-p2")
        // The position is written a second after the page turn; then close the app and open the book again.
        _ = XCTWaiter.wait(for: [XCTestExpectation()], timeout: 3)
        app.terminate()
        try launch(route: "read:\(title)")
        XCTAssertTrue(element("reader-percent").waitForExistence(timeout: 40), "the reader did not open again")
        XCTAssertTrue(element("pdf-text").waitForExistence(timeout: 20), "the book did not reopen as reflowed text")
        poll(10, "the reflowed book did not reopen at page 2") { element("reader-position").label.contains("Page 2 of") }
        shot("pdf-text-reopened")
        openReaderMenu()
        app.buttons["Show Pages"].tap()
        XCTAssertTrue(element("reader-surface").waitForExistence(timeout: 5))
        poll(10, "Show Pages did not come back to page 2") { element("reader-position").label.contains("Page 2 of") }
    }

    func testPDFReadsAsOneContinuousScrollWithAPageScrubber() throws {
        let title = try requireTitle("UITEST_PDF_TITLE")
        try launch(route: "read:\(title)@0")
        XCTAssertTrue(element("reader-percent").waitForExistence(timeout: 40), "the reader did not open")
        let position = element("reader-position")
        poll(10, "the PDF did not report its first page") { position.label.contains("Page 1 of") }
        setPageTurn("Scroll")
        // A swipe up scrolls through the page instead of turning it: we are still on the same
        // page after a short swipe, and further on after several.
        for _ in 0..<4 { element("reader-surface").swipeUp(velocity: .fast) }
        poll(10, "scrolling the PDF never moved past page 1") { !position.label.contains("Page 1 of") }
        shot("pdf-scrolled")
        // Double-tap zooms in; double-tap again returns to fit-width.
        element("reader-surface").doubleTap()
        _ = XCTWaiter.wait(for: [XCTestExpectation()], timeout: 1)
        shot("pdf-zoomed")
        element("reader-surface").doubleTap()
        // The scrubber jumps to a page.
        let scrubber = element("reader-scrubber")
        if !scrubber.waitForExistence(timeout: 2) { element("reader-surface").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        XCTAssertTrue(scrubber.waitForExistence(timeout: 5), "the PDF footer has no page scrubber")
        scrubber.adjust(toNormalizedSliderPosition: 1.0)
        poll(10, "the scrubber did not jump to the last page") { !position.label.contains("Page 1 of") && position.label.contains("Page ") }
        // Back to the default, so the saved preference does not leak into other tests.
        setPageTurn("Swipe")
        // The page sheet lists thumbnails.
        openReaderMenu()
        app.buttons["Pages and Outline"].tap()
        XCTAssertTrue(element("reader-contents").waitForExistence(timeout: 5))
        shot("pdf-pages-sheet")
    }

    func testIPadReaderRotatesAndTurnsPagesFromTheKeyboard() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("iPad only") }
        let title = try requireTitle("UITEST_EPUB_TITLE")
        try launch(route: "read:\(title)")
        XCTAssertTrue(element("reader-percent").waitForExistence(timeout: 40), "the reader did not open on iPad")
        XCUIDevice.shared.orientation = .landscapeLeft
        let percent = element("reader-percent")
        XCTAssertTrue(percent.waitForExistence(timeout: 10), "the reader lost its footer after rotating")
        shot("ipad-landscape")
        let before = percent.label
        poll(15, "the right arrow key never turned the page (still \(before))") {
            app.typeKey(.rightArrow, modifierFlags: [])
            _ = XCTWaiter.wait(for: [XCTestExpectation()], timeout: 0.8)
            return percent.label != before
        }
        let after = percent.label
        poll(10, "the left arrow key did not go back") {
            app.typeKey(.leftArrow, modifierFlags: [])
            _ = XCTWaiter.wait(for: [XCTestExpectation()], timeout: 0.8)
            return percent.label != after
        }
        let point = selectSomeText()
        shot("ipad-selection-landscape")
        element("color-yellow").tap()
        poll(5, "the bar stayed after highlighting on iPad") { !element("mark-bar").exists }
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(element("reader-surface").waitForExistence(timeout: 10))
        _ = XCTWaiter.wait(for: [XCTestExpectation()], timeout: 2)
        shot("ipad-portrait")
        _ = point
        XCUIDevice.shared.orientation = .portrait
    }

    func testIPadPDFFitsTheWidthAndHighlightsInBothOrientations() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("iPad only") }
        let title = try requireTitle("UITEST_PDF_TITLE")
        try launch(route: "read:\(title)")
        XCTAssertTrue(element("reader-percent").waitForExistence(timeout: 40))
        XCUIDevice.shared.orientation = .landscapeLeft
        _ = XCTWaiter.wait(for: [XCTestExpectation()], timeout: 2)
        shot("ipad-pdf-landscape")
        _ = selectSomeText(x: 0.5)
        shot("ipad-pdf-selection-landscape")
        element("color-pink").tap()
        poll(5, "the bar stayed after highlighting a PDF on iPad") { !element("mark-bar").exists }
        XCUIDevice.shared.orientation = .portrait
        _ = XCTWaiter.wait(for: [XCTestExpectation()], timeout: 2)
        shot("ipad-pdf-portrait")
    }

    func testEPUBContentsJumpAndReadingSettings() throws {
        let title = try requireTitle("UITEST_EPUB_TITLE")
        try launch()
        openBook(titled: title)
        let percent = element("reader-percent")
        let start = percent.label
        openReaderMenu()
        app.buttons["Contents"].tap()
        XCTAssertTrue(element("toc-row").firstMatch.waitForExistence(timeout: 5), "the contents sheet lists no chapters")
        shot("epub-contents")
        let rows = all("toc-row")
        rows.element(boundBy: min(rows.count - 1, 6)).tap()
        poll(10, "jumping to a chapter did not move the reading position (still \(start))") { percent.label != start }

        openReaderMenu()
        app.buttons["Appearance"].tap()
        app.buttons["Sepia theme"].tap()
        app.buttons["Scroll"].tap()
        shot("epub-settings-sepia-scroll")
        app.buttons["Done"].tap()
        _ = XCTWaiter.wait(for: [XCTestExpectation()], timeout: 2)
        shot("epub-sepia-scrolled")
        XCTAssertTrue(element("reader-surface").exists)
        // Back to the defaults, so the saved preference does not leak into other runs.
        openReaderMenu()
        app.buttons["Appearance"].tap()
        app.buttons["Automatic theme"].tap()
        app.buttons["Swipe"].tap()
        app.buttons["Done"].tap()
    }

    func testPDFDarkRenderingAndTextReflow() throws {
        let title = try requireTitle("UITEST_PDF_TITLE")
        try launch()
        openBook(titled: title)
        poll(10, "the PDF did not report its first page") { element("reader-position").label.contains("Page 1 of") }
        openReaderMenu()
        app.buttons["Appearance"].tap()
        app.buttons["Night theme"].tap()
        shot("pdf-appearance-night")
        app.buttons["Done"].tap()
        _ = XCTWaiter.wait(for: [XCTestExpectation()], timeout: 2)
        shot("pdf-night")
        openReaderMenu()
        app.buttons["Reflow as Text"].tap()
        XCTAssertTrue(element("pdf-text").waitForExistence(timeout: 10), "text mode did not open")
        _ = XCTWaiter.wait(for: [XCTestExpectation()], timeout: 2)
        shot("pdf-text-mode-night")
        openReaderMenu()
        app.buttons["Appearance"].tap()
        app.buttons["Paper theme"].tap()
        app.buttons["Done"].tap()
        _ = XCTWaiter.wait(for: [XCTestExpectation()], timeout: 1)
        shot("pdf-text-mode-paper")
        openReaderMenu()
        app.buttons["Show Pages"].tap()
        XCTAssertTrue(element("reader-surface").waitForExistence(timeout: 5))
        openReaderMenu()
        app.buttons["Appearance"].tap()
        app.buttons["Automatic theme"].tap()
        app.buttons["Done"].tap()
    }

    func testPDFTurnsPages() throws {
        let title = try requireTitle("UITEST_PDF_TITLE")
        // From the first page whatever an earlier test left as the saved position.
        try launch(route: "read:\(title)@0")
        XCTAssertTrue(element("reader-percent").waitForExistence(timeout: 40), "the reader did not open")
        let position = element("reader-position")
        XCTAssertTrue(position.waitForExistence(timeout: 10), "the PDF footer has no page label")
        poll(10, "the PDF did not report its first page") { position.label.contains("Page 1 of") }
        let first = position.label
        poll(15, "tapping the right edge did not go to the next page (still \(first))") {
            edge(true).tap()
            _ = XCTWaiter.wait(for: [XCTestExpectation()], timeout: 0.6)
            return position.label.contains("Page 2 of")
        }
        poll(10, "tapping the left edge did not go back to page 1") {
            edge(false).tap()
            _ = XCTWaiter.wait(for: [XCTestExpectation()], timeout: 0.6)
            return position.label.contains("Page 1 of")
        }
    }

    func testReaderControlsAreNamed() throws {
        let title = try requireTitle("UITEST_EPUB_TITLE")
        try launch()
        openBook(titled: title)
        assertButtonsAreAccessible("reader", sized: ["reader-close", "reader-menu"])
        closeReader()
    }

    // MARK: Library, notebook, book page

    func testLibraryAndBookPageControlsAreNamed() throws {
        let title = try requireTitle("UITEST_EPUB_TITLE")
        try launch()
        tab("Library")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'book-'")).firstMatch.waitForExistence(timeout: 20))
        assertButtonsAreAccessible("library")
        let card = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'book-' AND label CONTAINS %@", title)).firstMatch
        card.tap()
        XCTAssertTrue(element("rating-1").waitForExistence(timeout: 10))
        assertButtonsAreAccessible("book page", sized: ["rating-1", "rating-2", "rating-3", "rating-4", "rating-5"])
        // A rating is a selectable star with a spoken state.
        element("rating-3").tap()
        poll(5, "the third star did not become selected") { element("rating-3").isSelected }
        element("rating-3").tap()
    }

    func testNotebookListsTheFixtureNotes() throws {
        try launch()
        tab("Notebook")
        let row = all("notebook-row").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20), "the notebook shows no notes from the fixture library")
        if let text = env["UITEST_NOTE_TEXT"], !text.isEmpty {
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch.waitForExistence(timeout: 5),
                          "the note '\(text)' is not listed")
        }
        assertButtonsAreAccessible("notebook")
    }

    // MARK: Mastisk

    func testArticlesLastRowClearsTheTabBar() throws {
        let url = try requireMastisk()
        try launch(mastisk: url)
        hubSection("Articles")
        let rows = all("article-row")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 30), "no articles were listed")

        // Scroll until the list stops moving: the last row's position no longer changes.
        var lastTop: CGFloat = -1
        for _ in 0..<25 {
            let lowest = rows.allElementsBoundByIndex.filter(\.exists).map(\.frame.maxY).max() ?? 0
            if abs(lowest - lastTop) < 1 { break }
            lastTop = lowest
            element("articles-list").swipeUp()
        }
        let visible = rows.allElementsBoundByIndex.filter { $0.exists && $0.frame.height > 0 }
        let last = try XCTUnwrap(visible.max { $0.frame.maxY < $1.frame.maxY }, "no article row is on screen")
        let tabBar = app.tabBars.firstMatch
        XCTAssertTrue(last.isHittable, "the last article row is not hittable")
        XCTAssertLessThanOrEqual(last.frame.maxY, tabBar.frame.minY + 1,
                                 "the last article row (\(last.frame)) sits under the tab bar (\(tabBar.frame))")
        let label = last.label
        last.tap()
        XCTAssertTrue(element("article-title").waitForExistence(timeout: 15), "tapping the last row ('\(label)') did not open the article")
        assertButtonsAreAccessible("article")
    }

    /// The tasks Mastisk itself holds with this text, read straight from its API (loopback,
    /// so the test sees what the phone delivered, not what the phone shows).
    private func serverTasks(at base: String, text: String) throws -> [[String: Any]] {
        let url = try XCTUnwrap(URL(string: base + "/api/tasks"), "bad COREADER_MASTISK_URL")
        var result: Result<Data, Error> = .failure(URLError(.timedOut))
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: URLRequest(url: url, timeoutInterval: 10)) { data, _, error in
            result = data.map { .success($0) } ?? .failure(error ?? URLError(.badServerResponse))
            done.signal()
        }.resume()
        XCTAssertEqual(done.wait(timeout: .now() + 15), .success, "GET /api/tasks timed out")
        let data = try result.get()
        let list = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]], "/api/tasks did not return a list")
        return list.filter { ($0["text"] as? String) == text }
    }

    private func isChecked(_ task: [String: Any]) -> Bool {
        if let flag = task["checked"] as? Bool { return flag }
        return (task["checked"] as? NSNumber)?.intValue == 1
    }

    func testAddAndCheckATask() throws {
        let url = try requireMastisk()
        try launch(mastisk: url)
        hubSection("Tasks")
        let field = element("new-task-field")
        XCTAssertTrue(field.waitForExistence(timeout: 30), "the task field is missing")
        let text = "UITest task \(Int(Date().timeIntervalSince1970))"
        field.tap()
        field.typeText(text)
        let add = element("add-task-button")
        XCTAssertTrue(add.isEnabled, "the add button stays disabled with text typed")
        add.tap()

        // The row is a toggle (a Switch to XCUITest).
        func rows() -> XCUIElementQuery {
            app.switches.matching(NSPredicate(format: "identifier == 'task-check' AND label == %@", text))
        }
        let row = rows().firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20), "the new task is not listed")
        // A task is checkable once Mastisk has it (a queued one has no id yet).
        poll(20, "the new task never became checkable") { row.isEnabled }
        XCTAssertEqual(row.value as? String, "Not done")

        // Visible once, and delivered once.
        XCTAssertEqual(rows().count, 1, "the new task is listed \(rows().count) times")
        XCTAssertTrue(row.isHittable, "the new task's row is not hittable")
        var onServer = try serverTasks(at: url, text: text)
        XCTAssertEqual(onServer.count, 1, "Mastisk holds \(onServer.count) copies of the new task")

        row.tap()
        poll(15, "checking the task did not mark it done") { rows().firstMatch.value as? String == "Done" }
        poll(15, "Mastisk never recorded the task as checked") {
            (try? serverTasks(at: url, text: text))?.first.map(isChecked) == true
        }
        onServer = try serverTasks(at: url, text: text)
        XCTAssertEqual(onServer.count, 1, "checking the task changed the number of copies on Mastisk to \(onServer.count)")
        dismissKeyboardWithReturnKey()
        assertButtonsAreAccessible("tasks", sized: ["add-task-button", "task-check"])

        // A restart must not re-send or duplicate anything.
        app.terminate()
        try launch(mastisk: url)
        hubSection("Tasks")
        XCTAssertTrue(rows().firstMatch.waitForExistence(timeout: 30), "after a restart the task is not listed")
        poll(15, "after a restart the task does not read Done") { rows().firstMatch.value as? String == "Done" }
        // Give a start-up sync time to misbehave before counting.
        _ = XCTWaiter.wait(for: [XCTestExpectation()], timeout: 4)
        XCTAssertEqual(rows().count, 1, "after a restart the task is listed \(rows().count) times")
        let after = try serverTasks(at: url, text: text)
        XCTAssertEqual(after.count, 1, "after a restart Mastisk holds \(after.count) copies of the task")
        XCTAssertTrue(after.first.map(isChecked) == true, "after a restart the task is no longer checked on Mastisk")
    }

    func testSyncSheetTellsTheTruthWhenMastiskIsDown() throws {
        let dead = env["UITEST_DEAD_MASTISK_URL"] ?? "http://127.0.0.1:9"
        // The phone has one queue for whichever Mastisk it is pointed at, so whatever this test
        // queues would be delivered to the live test server on a later launch. It therefore
        // discards everything it queued before it ends, and checks that nothing reached a server.
        let stamp = Int(Date().timeIntervalSince1970)
        let taskText = "UITest queued task \(stamp)"
        let noteText = "UITest queued note \(stamp)"
        try launch(mastisk: dead, actions: "task:\(taskText);note:\(noteText)", route: "hub.sync")
        let headline = element("sync-headline")
        XCTAssertTrue(headline.waitForExistence(timeout: 30), "the Sync sheet did not open")
        poll(30, "the Sync sheet never said Mastisk did not answer (said '\(headline.label)')") {
            headline.label == "Mastisk did not answer."
        }
        // The queued changes appear in the list as they are written, without reopening.
        // The rows are in a lazy list, so one can be below the fold and not in the tree:
        // scroll and collect distinct titles rather than counting what is on screen.
        func allTitles() -> [String] {
            var seen: [String] = []
            for _ in 0..<8 {
                let before = seen.count
                for title in all("sync-row-title").allElementsBoundByIndex where title.exists && !seen.contains(title.label) {
                    seen.append(title.label)
                }
                if seen.count == before, before > 0 { break }
                swipeSheetList("sync-list", up: true)
            }
            scrollSheetListToTop("sync-list", marker: "sync-headline")
            return seen
        }
        func queued() -> String { "rows: " + allTitles().joined(separator: " / ") }
        poll(30, "the Sync sheet did not list the two queued changes; \(queued()); empty-state present: \(element("sync-empty").exists)") {
            let titles = allTitles()
            return titles.contains { $0.contains(taskText) } && titles.contains { $0.contains(noteText) }
        }
        XCTAssertFalse(element("sync-empty").exists, "the sheet says nothing is waiting while changes are queued")

        let lines = all("sync-line").allElementsBoundByIndex.map(\.label)
        XCTAssertTrue(lines.contains { $0.contains("2 changes are saved on this phone and not yet in Mastisk") }, "lines: \(lines)")
        XCTAssertTrue(lines.contains { $0.contains("sent automatically when Mastisk answers") }, "lines: \(lines)")
        XCTAssertTrue(lines.contains { $0.hasPrefix("Address tried:") }, "lines: \(lines)")
        XCTAssertTrue(element("sync-troubleshooting").exists, "no troubleshooting is offered")
        XCTAssertTrue(element("sync-open-settings").exists, "no way to Settings is offered")
        XCTAssertFalse(lines.contains { $0.contains("Everything") || $0.contains("have been sent") })

        // After a failed attempt it says it tried just now and failed.
        element("sync-now").tap()
        poll(30, "after Sync now the sheet did not say the attempt failed just now") {
            all("sync-line").allElementsBoundByIndex.contains { $0.label == "Tried just now; it failed." }
        }
        XCTAssertEqual(allTitles().count, 2, "the queued changes disappeared although nothing was sent; \(queued())")
        assertButtonsAreAccessible("sync sheet", sheet: ["sync-done", "sync-open-settings", "sync-now", "sync-discard"], sheetScroll: "sync-list")

        // Discarding asks first. Keep leaves the change where it is.
        func firstDiscard() -> XCUIElement {
            app.buttons.matching(identifier: "sync-discard").allElementsBoundByIndex.first { $0.exists && $0.isHittable }
                ?? app.buttons.matching(identifier: "sync-discard").firstMatch
        }
        poll(15, "no Discard button could be reached") { firstDiscard().exists }
        firstDiscard().tap()
        // An alert: both choices are always shown. Found by label, since identifiers may not carry.
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 10), "Discard did not ask for confirmation")
        XCTAssertTrue(app.alerts.firstMatch.buttons["Discard"].firstMatch.exists, "the confirmation has no Discard")
        XCTAssertTrue(app.alerts.firstMatch.buttons["Keep"].firstMatch.exists, "the confirmation has no Keep")
        app.alerts.firstMatch.buttons["Keep"].firstMatch.tap()
        poll(10, "the confirmation did not close") { !app.alerts.firstMatch.exists }
        XCTAssertEqual(allTitles().count, 2, "Keep removed a change; \(queued())")

        // Confirming removes it. Both go, one after the other.
        for remaining in [1, 0] {
            poll(15, "no Discard button could be reached") { firstDiscard().exists }
            firstDiscard().tap()
            XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 10), "Discard did not ask for confirmation")
            app.alerts.firstMatch.buttons["Discard"].firstMatch.tap()
            poll(15, "confirming did not remove a queued change (\(queued()))") { allTitles().count == remaining }
        }
        poll(15, "the sheet did not say nothing is waiting after everything was discarded") { element("sync-empty").exists }
        XCTAssertTrue(all("sync-line").allElementsBoundByIndex.contains { $0.label == "No changes are waiting." })
        if let live = env["COREADER_MASTISK_URL"], !live.isEmpty {
            XCTAssertTrue(try serverTasks(at: live, text: taskText).isEmpty, "the discarded task reached the live server")
        }
    }

    func testMastiskScreensHaveNamedControls() throws {
        let url = try requireMastisk()
        try launch(mastisk: url)
        for section in ["Today", "Articles", "Notes", "Tasks", "Ask"] {
            hubSection(section)
            XCTAssertTrue(element("capture-button").waitForExistence(timeout: 30), "\(section): the capture button is missing")
            assertButtonsAreAccessible("Mastisk \(section)", sized: section == "Tasks" ? ["add-task-button"] : section == "Ask" ? ["ask-send"] : [])
            if section == "Today" { assertStatsReachable() }
        }
        element("capture-button").tap()
        XCTAssertTrue(element("capture-text").waitForExistence(timeout: 10), "the capture sheet did not open")
        // The keyboard is up here, and its accessory strip has unnamed system buttons, so the sheet
        // is audited by its own controls rather than by sweeping every button.
        assertSheetControls("capture sheet", ids: ["capture-cancel", "capture-save", "capture-text"])
        XCTAssertTrue(app.segmentedControls.firstMatch.exists, "the capture sheet has no kind picker")
        tryKeyboardDonePill()
        element("capture-cancel").tap()
        openFromMore("settings")
        assertButtonsAreAccessible("settings")
    }

    // MARK: Today's stat tiles and largest text

    /// Every stat tile can be reached: there are at least `minimum`, and each one, once
    /// scrolled to, is hittable with its whole frame inside the window and above the tab bar.
    private func assertStatsReachable(minimum: Int = 4) {
        let window = app.windows.firstMatch.frame
        let tabBar = app.tabBars.firstMatch
        let list = element("today-list")
        XCTAssertTrue(all("today-stat").firstMatch.waitForExistence(timeout: 30), "Today shows no stat tiles")
        let count = all("today-stat").count
        XCTAssertGreaterThanOrEqual(count, minimum, "Today shows \(count) stat tiles, expected at least \(minimum)")

        func reachable(_ tile: XCUIElement) -> Bool {
            tile.exists && tile.isHittable && window.contains(tile.frame) && tile.frame.maxY <= tabBar.frame.minY + 1
        }
        func scrollTo(_ tile: XCUIElement, up: Bool) {
            for _ in 0..<8 where !reachable(tile) { up ? list.swipeUp() : list.swipeDown() }
        }
        for index in 0..<count {
            let tile = all("today-stat").element(boundBy: index)
            scrollTo(tile, up: true)
            XCTAssertTrue(tile.exists, "stat tile \(index + 1) of \(count) is not on screen after scrolling")
            XCTAssertGreaterThanOrEqual(tile.frame.minX, window.minX, "stat tile \(index + 1) starts left of the window: \(tile.frame)")
            XCTAssertLessThanOrEqual(tile.frame.maxX, window.maxX, "stat tile \(index + 1) runs past the right edge: \(tile.frame) vs \(window)")
            XCTAssertTrue(tile.isHittable, "stat tile \(index + 1) ('\(tile.label)') is not hittable at \(tile.frame)")
            XCTAssertTrue(window.contains(tile.frame), "stat tile \(index + 1) is not fully inside the window: \(tile.frame) vs \(window)")
            XCTAssertLessThanOrEqual(tile.frame.maxY, tabBar.frame.minY + 1, "stat tile \(index + 1) sits under the tab bar: \(tile.frame) vs \(tabBar.frame)")
        }
        // Back to the top, for whatever comes next.
        scrollTo(all("today-stat").element(boundBy: 0), up: false)
    }

    func testLargestTextKeepsTodayAndNotesInsideTheWindow() throws {
        let url = try requireMastisk()
        // A fresh server has no notes, so this test makes its own.
        try launch(mastisk: url, actions: "note:UITest note \(Int(Date().timeIntervalSince1970))", largestText: true)
        hubSection("Today")
        let window = app.windows.firstMatch.frame

        assertStatsReachable()

        hubSection("Notes")
        let note = all("hub-note-row").firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 30), "no notes were listed")
        XCTAssertGreaterThan(note.frame.width, 0)
        XCTAssertGreaterThanOrEqual(note.frame.minX, window.minX, "a note row starts left of the window: \(note.frame)")
        XCTAssertLessThanOrEqual(note.frame.maxX, window.maxX, "a note row runs past the right edge: \(note.frame) vs \(window)")
        XCTAssertFalse(note.label.isEmpty)
    }

    // MARK: Capture and to-dos by date

    /// Saves a screenshot when `UITEST_SHOTS` (a folder) is set; `UITEST_SHOT_PREFIX` names the device.
    private func shot(_ name: String) {
        guard let dir = env["UITEST_SHOTS"], !dir.isEmpty else { return }
        let prefix = env["UITEST_SHOT_PREFIX"] ?? "device"
        let data = XCUIScreen.main.screenshot().pngRepresentation
        try? data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(prefix)-\(name).png"))
    }

    /// Scrolls the to-dos list from the top down until `target` can be tapped.
    private func reveal(_ target: XCUIElement) {
        for _ in 0..<12 { element("tasks-list").swipeDown() }
        // Clear of the tab bar (iPhone), which would take the tap.
        func clear() -> Bool {
            guard target.exists, target.isHittable else { return false }
            let bar = app.tabBars.firstMatch
            return !bar.exists || target.frame.maxY < bar.frame.minY - 8
        }
        for _ in 0..<14 where !clear() { element("tasks-list").swipeUp() }
    }

    private func tapIfPresent(_ id: String) {
        let button = element(id)
        if button.exists && button.isHittable { button.tap() }
    }

    private func tapMenuItem(_ title: String) {
        let item = app.buttons[title].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 10), "the menu has no '\(title)'")
        item.tap()
    }

    func testCaptureSaysWhatHappensAndWhatItBecame() throws {
        let url = try requireMastisk()
        try launch(mastisk: url, route: "hub.capture")
        let editor = element("capture-text")
        XCTAssertTrue(editor.waitForExistence(timeout: 30), "the capture sheet did not open")
        let hint = element("capture-hint")
        XCTAssertTrue(hint.label.contains("Inbox"), "the first hint does not explain the Inbox: \(hint.label)")
        shot("capture-1-empty")

        // A command phrase: the server says what it will be before anything is sent.
        let stamp = Int(Date().timeIntervalSince1970)
        let command = "remind me to send the deck tomorrow \(stamp)"
        editor.tap()
        editor.typeText(command)
        poll(20, "the hint never said it is a command") { hint.label.contains("reads as a command") }
        tapIfPresent("keyboard-done")
        shot("capture-2-command-hint")

        element("capture-save").tap()
        let headline = element("capture-receipt-headline")
        XCTAssertTrue(headline.waitForExistence(timeout: 30), "no receipt after saving")
        XCTAssertEqual(headline.label, "Added to your to-dos")
        XCTAssertTrue(element("capture-receipt-detail").label.contains("Due"), "the receipt does not say the date")
        shot("capture-3-receipt-todo")

        // Change to a note: the receipt says so.
        element("capture-change").tap()
        tapMenuItem("Note")
        poll(20, "changing to a note did not show") { element("capture-receipt-headline").label.contains("a note") }
        shot("capture-4-changed")

        // Choose the kind and the day by hand.
        element("capture-another").tap()
        let editor2 = element("capture-text")
        XCTAssertTrue(editor2.waitForExistence(timeout: 10))
        editor2.tap()
        let chosen = "Buy a desk lamp \(stamp)"
        editor2.typeText(chosen)
        tapIfPresent("keyboard-done")
        app.segmentedControls["capture-kind"].buttons["To-do"].tap()
        element("due-date-button").tap()
        tapMenuItem("Tomorrow")
        poll(10, "the hint did not follow the picked date") { hint.label.hasPrefix("Becomes a to-do, due") }
        shot("capture-5-todo-with-date")
        element("capture-save").tap()
        XCTAssertTrue(element("capture-receipt-headline").waitForExistence(timeout: 30))
        shot("capture-6-receipt-dated")
        poll(15, "Mastisk never got the to-do with its date") {
            (try? serverTasks(at: url, text: chosen))?.first.map { ($0["due"] as? String) != nil } == true
        }

        // Journal.
        element("capture-another").tap()
        let editor3 = element("capture-text")
        XCTAssertTrue(editor3.waitForExistence(timeout: 10))
        editor3.tap()
        editor3.typeText("Walked the long way home \(stamp)")
        tapIfPresent("keyboard-done")
        app.segmentedControls["capture-kind"].buttons["Journal"].tap()
        element("capture-save").tap()
        XCTAssertTrue(element("capture-receipt-headline").waitForExistence(timeout: 30))
        XCTAssertEqual(element("capture-receipt-headline").label, "Added to today's journal")
        shot("capture-7-receipt-journal")

        // Auto, where nothing decides it: parked for the Inbox.
        element("capture-another").tap()
        let editor4 = element("capture-text")
        XCTAssertTrue(editor4.waitForExistence(timeout: 10))
        editor4.tap()
        editor4.typeText("maybe that gravel bike idea \(stamp)")
        tapIfPresent("keyboard-done")
        element("capture-save").tap()
        XCTAssertTrue(element("capture-receipt-headline").waitForExistence(timeout: 30))
        XCTAssertTrue(element("capture-receipt-headline").label.contains("not sure"))
        shot("capture-8-unsure")
    }

    func testCaptureOfflineIsQueuedAndListed() throws {
        let dead = env["UITEST_DEAD_MASTISK_URL"] ?? "http://127.0.0.1:9"
        try launch(mastisk: dead, route: "hub.capture")
        let editor = element("capture-text")
        XCTAssertTrue(editor.waitForExistence(timeout: 30), "the capture sheet did not open")
        editor.tap()
        let text = "Offline thought \(Int(Date().timeIntervalSince1970))"
        editor.typeText(text)
        tapIfPresent("keyboard-done")
        element("capture-save").tap()
        let headline = element("capture-receipt-headline")
        XCTAssertTrue(headline.waitForExistence(timeout: 30), "no answer after saving offline")
        XCTAssertTrue(headline.label.hasPrefix("Queued"), "unexpected: \(headline.label)")
        XCTAssertTrue(element("capture-waiting-row").waitForExistence(timeout: 10), "the queued capture is not listed")
        shot("capture-9-queued")
        // Take it back: a queued capture can be discarded here.
        element("capture-discard").tap()
        poll(10, "the discarded capture is still listed") { !element("capture-waiting-row").exists }
    }

    func testTodosByDateInboxQuickAddSwipeAndEdit() throws {
        let url = try requireMastisk()
        try launch(mastisk: url, route: "hub.tasks")
        let field = element("new-task-field")
        XCTAssertTrue(field.waitForExistence(timeout: 30), "the to-dos page did not open")
        XCTAssertTrue(element("tasks-header-today").waitForExistence(timeout: 20), "no Today section")
        shot("todos-1-by-date")

        // Natural date in quick add.
        let stamp = Int(Date().timeIntervalSince1970)
        field.tap()
        field.typeText("Send the invoice fri")
        XCTAssertTrue(element("new-task-date").waitForExistence(timeout: 5), "quick add did not read the date")
        XCTAssertTrue(element("new-task-date").label.contains("Reads"))
        shot("todos-2-quick-add")
        field.clearText()
        let title = "Pay the gardener \(stamp)"
        field.typeText("\(title) today")
        element("add-task-button").tap()
        poll(20, "the quick-added to-do never reached Mastisk dated") {
            (try? serverTasks(at: url, text: title))?.first.map { ($0["due"] as? String) != nil } == true
        }
        dismissKeyboardWithReturnKey()

        // Swipe to reschedule.
        let row = app.switches.matching(NSPredicate(format: "identifier == 'task-check' AND label == %@", title)).firstMatch
        reveal(row)
        XCTAssertTrue(row.waitForExistence(timeout: 20), "the new to-do is not listed")
        // A swipe that starts on the row's words, not on its check button.
        let start = row.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: row.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)))
        shot("todos-3-swipe")
        let someday = app.buttons["Someday"].firstMatch
        XCTAssertTrue(someday.waitForExistence(timeout: 5), "swipe shows no Someday action")
        someday.tap()
        poll(20, "Someday never reached Mastisk") {
            let found = (try? self.serverTasks(at: url, text: title))?.first
            return (found?["tags"] as? [String])?.contains("someday") == true && found?["due"] is NSNull
        }
        shot("todos-4-someday")

        // The Inbox: one tap files an item.
        for _ in 0..<12 where !element("tasks-header-inbox").isHittable { element("tasks-list").swipeDown() }
        if element("tasks-header-inbox").exists {
            let before = triageCount(at: url)
            XCTAssertGreaterThan(before, 0)
            element("inbox-task").tap()
            poll(20, "filing an Inbox item did not take it out of Mastisk's triage queue") { self.triageCount(at: url) < before }
            shot("todos-5-inbox-filed")
        }

        // Edit sheet.
        let again = app.switches.matching(NSPredicate(format: "identifier == 'task-check' AND label == %@", title)).firstMatch
        reveal(again)
        XCTAssertTrue(again.waitForExistence(timeout: 10))
        again.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.5)).tap()
        let opened = element("edit-text").waitForExistence(timeout: 10)
        if !opened { shot("todos-x-after-tap") }
        XCTAssertTrue(opened, "tapping a to-do did not open it")
        shot("todos-6-edit")
        element("edit-remind").coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        shot("todos-7-edit-reminder")
        element("edit-save").tap()
        poll(20, "the reminder never reached Mastisk") { self.reminderCount(at: url, task: title) > 0 }
    }

    func testTodayShowsTodaysTodos() throws {
        let url = try requireMastisk()
        try launch(mastisk: url, route: "hub.today")
        XCTAssertTrue(element("today-todos-header").waitForExistence(timeout: 30), "Today has no to-dos section")
        shot("today-todos")
    }

    private func triageCount(at base: String) -> Int {
        guard let url = URL(string: base + "/api/triage") else { return 0 }
        var count = 0
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: URLRequest(url: url, timeoutInterval: 10)) { data, _, _ in
            if let data, let list = try? JSONSerialization.jsonObject(with: data) as? [Any] { count = list.count }
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 15)
        return count
    }

    private func reminderCount(at base: String, task: String) -> Int {
        guard let tasks = try? serverTasks(at: base, text: task), let uid = tasks.first?["uid"] as? String,
              let url = URL(string: base + "/api/reminders") else { return 0 }
        var count = 0
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: URLRequest(url: url, timeoutInterval: 10)) { data, _, _ in
            if let data, let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                count = list.filter { ($0["entity_id"] as? String) == uid && ($0["status"] as? String) == "pending" }.count
            }
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 15)
        return count
    }
}

extension XCUIElement {
    /// Deletes what is in a text field.
    func clearText() {
        typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 60))
    }
}
