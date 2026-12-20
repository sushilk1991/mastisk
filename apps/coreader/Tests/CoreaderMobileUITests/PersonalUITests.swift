import XCTest

// The personal screens' writes, against a throwaway Mastisk (the screen re-reads the server after
// each write, so a changed value on screen is the round trip). Needs COREADER_LIBRARY and
// COREADER_MASTISK_URL, and the seeded sandbox: routines (Morning pages...), the project
// kitchen-renovation, the person maya-patel and the content piece weekly-newsletter-51.
// Each test puts back what it changed, except the interaction, which is an append.

final class PersonalUITests: XCTestCase {
    private let env = ProcessInfo.processInfo.environment
    private var app: XCUIApplication!

    override func setUpWithError() throws { continueAfterFailure = false }

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }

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

    private func value(_ element: XCUIElement) -> String { (element.value as? String) ?? "" }

    /// Taps `element` and waits for its accessibility value to become something else.
    private func flip(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let before = value(element)
        element.tap()
        let changed = NSPredicate { _, _ in self.value(element) != before }
        let wait = XCTNSPredicateExpectation(predicate: changed, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [wait], timeout: 20), .completed, "value stayed '\(before)' after the tap", file: file, line: line)
    }

    func testRoutineIsCheckedOffAndTakenBack() throws {
        try launch(route: "section:routines")
        let check = element("routine-check")
        XCTAssertTrue(check.waitForExistence(timeout: 30), "no routine listed")
        let start = value(check)
        flip(check)
        XCTAssertNotEqual(value(check), start)
        flip(check)
        XCTAssertEqual(value(check), start)
    }

    func testMilestoneIsTickedAndUnticked() throws {
        try launch(route: "section:projects:kitchen-renovation")
        let row = element("milestone-row")
        XCTAssertTrue(row.waitForExistence(timeout: 30), "no milestone listed")
        XCTAssertTrue(element("project-todos-empty").exists || app.staticTexts["Compare quotes for countertop"].exists, "the project's to-do section is missing")
        let start = value(row)
        flip(row)
        flip(row)
        XCTAssertEqual(value(row), start)
    }

    func testInteractionIsLoggedOnAPerson() throws {
        try launch(route: "section:people:maya-patel")
        let field = element("interaction-field")
        XCTAssertTrue(field.waitForExistence(timeout: 30), "no interaction field")
        let text = "Test call \(Int(Date().timeIntervalSince1970))"
        field.tap()
        field.typeText(text)
        element("interaction-add").tap()
        XCTAssertTrue(app.staticTexts[text].waitForExistence(timeout: 20), "the logged interaction did not show up after the round trip")
    }

    func testContentPieceMovesToAnotherStage() throws {
        try launch(route: "section:content:weekly-newsletter-51")
        let stage = element("content-stage")
        XCTAssertTrue(stage.waitForExistence(timeout: 30), "no stage menu")
        func choose(_ name: String) {
            stage.tap()
            app.buttons[name].firstMatch.tap()
            let moved = NSPredicate(format: "label CONTAINS %@", name)
            let wait = XCTNSPredicateExpectation(predicate: moved, object: stage)
            XCTAssertEqual(XCTWaiter().wait(for: [wait], timeout: 20), .completed, "the stage did not become \(name)")
        }
        choose("Waiting")
        choose("Editing")
    }
}
