import XCTest

// The Graph screen against a throwaway Mastisk (same environment as CoreaderMobileUITests:
// TEST_RUNNER_COREADER_LIBRARY and TEST_RUNNER_COREADER_MASTISK_URL; both are required).
// The map is one drawn view, so pages are tapped by position, not by identifier.

final class GraphUITests: XCTestCase {
    private let env = ProcessInfo.processInfo.environment
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        guard let library = env["COREADER_LIBRARY"], !library.isEmpty, let mastisk = env["COREADER_MASTISK_URL"], !mastisk.isEmpty else {
            throw XCTSkip("COREADER_LIBRARY and COREADER_MASTISK_URL are required")
        }
        app = XCUIApplication()
        app.launchEnvironment["COREADER_LIBRARY"] = library
        app.launchEnvironment["COREADER_MASTISK_URL"] = mastisk
        app.launchEnvironment["COREADER_DEBUG_ROUTE"] = "graph"
        app.launch()
    }

    /// Kept with the test results so the screens can be looked at (`xcresulttool export attachments`).
    private func snap(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }

    /// Waits for the picture: the recenter button only exists once the map is on screen.
    private func waitForMap() {
        XCTAssertTrue(element("graph-counts").waitForExistence(timeout: 60), "the graph never loaded")
        XCTAssertTrue(element("graph-fit").waitForExistence(timeout: 60), "the map did not appear")
    }

    func testKindChipsShowTheirStateAndHideAKind() {
        waitForMap()
        let chip = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Concept'")).firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 10), "no Concept chip")
        XCTAssertEqual(chip.value as? String, "shown")
        chip.tap()
        XCTAssertEqual(chip.value as? String, "hidden")
        snap("chip-off")
        chip.tap()
        XCTAssertEqual(chip.value as? String, "shown")
    }

    func testOpensOnAFewDozenPagesAndShowMoreAddsSome() {
        waitForMap()
        let counts = element("graph-counts")
        let before = Int((counts.label.split(separator: " ").first ?? "").replacingOccurrences(of: ",", with: "")) ?? 0
        XCTAssertTrue((20...120).contains(before), "opened on \(before) pages, not a neighbourhood")
        snap("opened")
        element("graph-more").tap()
        let more = NSPredicate { _, _ in (Int((counts.label.split(separator: " ").first ?? "").replacingOccurrences(of: ",", with: "")) ?? 0) > before }
        wait(for: [expectation(for: more, evaluatedWith: nil)], timeout: 10)
        snap("more")
    }

    func testTapAPageThenReadItAndExpandIt() {
        waitForMap()
        let title = element("graph-card-title")
        // The map is centred on its pages; try a few spots until one lands on a page.
        let spots = [(0.5, 0.5), (0.45, 0.55), (0.55, 0.45), (0.4, 0.5), (0.6, 0.55), (0.5, 0.65), (0.5, 0.35)]
        var hit = false
        for (x, y) in spots where !hit {
            app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap()
            hit = title.waitForExistence(timeout: 2)
        }
        XCTAssertTrue(hit, "tapping the map never selected a page")
        XCTAssertTrue(element("graph-open").exists)
        snap("selected")
        XCTAssertTrue(element("graph-expand").waitForExistence(timeout: 5))
    }

    /// A walk through the screen for the screenshots: select, expand, drag a page, search, switch a kind off.
    func testTour() {
        waitForMap()
        sleep(3)
        snap("tour-1-opened")
        let spots = [(0.5, 0.5), (0.45, 0.55), (0.55, 0.45), (0.4, 0.5), (0.6, 0.55), (0.5, 0.65), (0.5, 0.35)]
        for (x, y) in spots where !element("graph-card-title").exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap()
            _ = element("graph-card-title").waitForExistence(timeout: 1.5)
        }
        sleep(1)
        snap("tour-2-selected")
        if element("graph-expand").isEnabled { element("graph-expand").tap(); sleep(3); snap("tour-3-expanded") }
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        from.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.35)))
        usleep(400_000)
        snap("tour-4-dragging")
        sleep(3)
        element("graph-more").tap(); sleep(3)
        snap("tour-5-more")
        let search = app.searchFields.firstMatch
        if search.waitForExistence(timeout: 3) {
            search.tap(); search.typeText("verifier")
            sleep(1)
            snap("tour-6-search")
            app.keyboards.buttons["search"].tap()
            sleep(3)
            snap("tour-7-flown")
        }
    }

    /// iPad, landscape: the inspector sits beside the map at full height.
    func testInspectorBesideTheMapOnIPadLandscape() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("iPad only") }
        XCUIDevice.shared.orientation = .landscapeLeft
        waitForMap()
        let inspector = element("graph-inspector")
        XCTAssertTrue(inspector.waitForExistence(timeout: 10), "no inspector in landscape")
        XCTAssertGreaterThan(inspector.frame.height, app.windows.firstMatch.frame.height * 0.6)
        XCTAssertGreaterThan(app.windows.firstMatch.frame.width, app.windows.firstMatch.frame.height)
    }
}
