import Foundation
import Testing
@testable import CoreaderKit

@Suite("Look-ups are not reading positions")
struct LookUpTests {
    @Test func linksToAPlaceAreLookUps() {
        #expect(DeepLink.annotation(bookID: "b", annotationID: "a").isLookUp)
        #expect(DeepLink.location(bookID: "b", locator: Locator(page: 0)).isLookUp)
        #expect(DeepLink.location(bookID: "b", locator: Locator(cfi: "epubcfi(/6/2)")).isLookUp)
        #expect(!DeepLink.book(id: "b").isLookUp)
    }

    @Test func everyLinkNamesItsBook() {
        #expect(DeepLink.book(id: "b").bookID == "b")
        #expect(DeepLink.annotation(bookID: "b", annotationID: "a").bookID == "b")
        #expect(DeepLink.location(bookID: "b", locator: Locator(page: 2)).bookID == "b")
    }

    @Test func layoutReportsAfterOpeningAreNotThePersons() {
        var settle = PageSettle()
        let t0 = Date(timeIntervalSince1970: 1_000)
        let opened = settle.isPersonMove(now: t0)                         // the page the book opened on
        let reflowed = settle.isPersonMove(now: t0.addingTimeInterval(0.4)) // a jump to a fraction, a reflow
        let turned = settle.isPersonMove(now: t0.addingTimeInterval(2))     // a page turn
        #expect(!opened && !reflowed && turned)
    }

    @Test func aMoveTheAppMadeIsQuietToo() {
        var settle = PageSettle()
        let t0 = Date(timeIntervalSince1970: 1_000)
        _ = settle.isPersonMove(now: t0)
        settle.expectMove(now: t0.addingTimeInterval(10))
        let synced = settle.isPersonMove(now: t0.addingTimeInterval(10.5))
        let turned = settle.isPersonMove(now: t0.addingTimeInterval(12))
        #expect(!synced && turned)
    }
}
