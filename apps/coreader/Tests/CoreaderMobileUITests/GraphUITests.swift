import XCTest

// The Graph screen against a throwaway Mastisk (same environment as CoreaderMobileUITests:
// TEST_RUNNER_COREADER_LIBRARY and TEST_RUNNER_COREADER_MASTISK_URL; both are required).
// The map is one GPU view, so pages are tapped by position, not by identifier.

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

    /// Waits for the picture: the fit button only exists once the map is on screen.
    private func waitForMap() {
        XCTAssertTrue(element("graph-counts").waitForExistence(timeout: 60), "the graph never loaded")
        XCTAssertTrue(element("graph-fit").waitForExistence(timeout: 240), "the map did not appear")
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

    func testTapAPageThenSeeItsNeighbourhoodAndGoBack() {
        waitForMap()
        let title = element("graph-card-title")
        // Pages are dense in the middle of the map; try a few spots until one lands on a page.
        let spots = [(0.55, 0.55), (0.5, 0.6), (0.6, 0.5), (0.45, 0.5), (0.55, 0.65), (0.4, 0.6)]
        var hit = false
        for (x, y) in spots where !hit {
            app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap()
            hit = title.waitForExistence(timeout: 2)
        }
        XCTAssertTrue(hit, "tapping the map never selected a page")
        snap("selected")
        let neighbours = element("graph-focus")
        XCTAssertTrue(neighbours.waitForExistence(timeout: 5))
        neighbours.tap()
        let overview = element("graph-overview")
        XCTAssertTrue(overview.waitForExistence(timeout: 5), "no Overview chip after Neighbours")
        snap("neighbours")
        overview.tap()
        XCTAssertFalse(overview.waitForExistence(timeout: 2))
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
