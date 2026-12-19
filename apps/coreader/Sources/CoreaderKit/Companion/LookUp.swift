import Foundation

extension DeepLink {
    /// Opening a book at one of these is a look-up (a citation, a note, an answer): the
    /// place it shows is somewhere the person went to check, not where they are reading. It
    /// must not become the saved reading position, and opening it is not "reading the book".
    public var isLookUp: Bool {
        switch self {
        case .book: false
        case .annotation, .location: true
        }
    }
}

/// Tells the person's page turns from the reader settling after it opened somewhere or was
/// moved by the app. Page reports come in a burst while the book lays out (and a link to a
/// fraction jumps once more), so the first report and the second or so after it are quiet.
public struct PageSettle: Sendable, Equatable {
    public static let quietSpan: TimeInterval = 1.5

    private var sawFirst = false
    private var quietUntil = Date.distantPast

    public init() {}

    /// The app moved the page itself (a synced position): reports for a moment are its own.
    public mutating func expectMove(now: Date) {
        quietUntil = now.addingTimeInterval(Self.quietSpan)
    }

    /// True when this page report is the person moving.
    public mutating func isPersonMove(now: Date) -> Bool {
        if !sawFirst {
            sawFirst = true
            expectMove(now: now)
            return false
        }
        return now >= quietUntil
    }
}
