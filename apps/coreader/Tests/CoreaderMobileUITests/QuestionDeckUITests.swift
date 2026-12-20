import XCTest

// The open-questions deck against a throwaway Mastisk: no refresh button in the bar, and every
// question is shown whole (its text ends inside the card). Needs COREADER_LIBRARY and
// COREADER_MASTISK_URL; UITEST_SHOTS=<folder> saves a screenshot of each card.

final class QuestionDeckUITests: XCTestCase {
    private let env = ProcessInfo.processInfo.environment
    private var wide: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    func testNoRefreshButtonAndEveryQuestionFitsItsCard() throws {
        continueAfterFailure = false
        guard let library = env["COREADER_LIBRARY"], let mastisk = env["COREADER_MASTISK_URL"], !library.isEmpty, !mastisk.isEmpty else {
            throw XCTSkip("COREADER_LIBRARY and COREADER_MASTISK_URL are not set")
        }
        let app = XCUIApplication()
        app.launchEnvironment["COREADER_LIBRARY"] = library
        app.launchEnvironment["COREADER_MASTISK_URL"] = mastisk
        app.launchEnvironment["COREADER_DEBUG_ROUTE"] = "section:openQuestions"
        app.launch()
        let card = app.descendants(matching: .any).matching(identifier: "deck-card").firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 40))
        for index in 0..<5 {
            for name in ["Refresh", "Reload", "Sync"] { XCTAssertFalse(app.navigationBars.buttons[name].exists, "\(name) button in the bar") }
            let question = card.staticTexts.element(boundBy: 1)
            XCTAssertTrue(question.exists)
            XCTAssertLessThanOrEqual(question.frame.maxY, card.frame.maxY, "card \(index): the question runs past the card")
            if let folder = env["UITEST_SHOTS"], !folder.isEmpty {
                try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
                try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(folder)/deck-\(index)-\(wide ? "ipad" : "iphone").png"))
            }
            app.buttons["deck-dismiss"].tap()
            XCTAssertTrue(card.waitForExistence(timeout: 5))
        }
    }

    /// Swipe left snoozes for 14 days, swipe up dismisses (neither writes to the server: the
    /// decisions live on the phone). Right opens the answer sheet, which is not saved here.
    func testSwipeLeftSnoozesSwipeUpDismissesSwipeRightAnswers() throws {
        continueAfterFailure = false
        guard let library = env["COREADER_LIBRARY"], let mastisk = env["COREADER_MASTISK_URL"], !library.isEmpty, !mastisk.isEmpty else {
            throw XCTSkip("COREADER_LIBRARY and COREADER_MASTISK_URL are not set")
        }
        let app = XCUIApplication()
        app.launchEnvironment["COREADER_LIBRARY"] = library
        app.launchEnvironment["COREADER_MASTISK_URL"] = mastisk
        app.launchEnvironment["COREADER_DEBUG_ROUTE"] = "section:openQuestions"
        app.launch()
        let card = app.descendants(matching: .any).matching(identifier: "deck-card").firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 40))
        let toast = app.descendants(matching: .any).matching(identifier: "deck-toast").firstMatch

        func drag(_ dx: CGFloat, _ dy: CGFloat) {
            let start = card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
            start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: dx, dy: dy)))
        }
        drag(-220, 0)
        XCTAssertTrue(toast.waitForExistence(timeout: 5), "swipe left decided nothing")
        XCTAssertTrue(app.staticTexts["Back in 14 days"].exists, "swipe left did not snooze")
        if let folder = env["UITEST_SHOTS"], !folder.isEmpty {
            try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(folder)/deck-snoozed-\(wide ? "ipad" : "iphone").png"))
        }
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        _ = XCTWaiter.wait(for: [XCTestExpectation()], timeout: 4)
        drag(0, -300)
        XCTAssertTrue(app.staticTexts["Dismissed"].waitForExistence(timeout: 5), "swipe up did not dismiss")
        _ = XCTWaiter.wait(for: [XCTestExpectation()], timeout: 1)
        drag(220, 0)
        XCTAssertTrue(app.textFields["answer-field"].waitForExistence(timeout: 5) || app.descendants(matching: .any).matching(identifier: "answer-field").firstMatch.waitForExistence(timeout: 5), "swipe right did not open the answer sheet")
        app.buttons["Cancel"].tap()
    }
}
