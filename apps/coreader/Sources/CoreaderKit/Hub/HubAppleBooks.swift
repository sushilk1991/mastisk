import Foundation

/// A book in the Apple Books library on the Mac that hosts Mastisk.
public struct HubAppleBook: Decodable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    /// Names joined with ", "; empty when Books has none.
    public var author: String
    /// "epub" or "pdf"
    public var format: String
    public var size: Int64?
    /// An earlier import of it is already in the library.
    public var imported: Bool
    /// The book's id in the library, when imported.
    public var bookId: String?
}

/// What importing one book did. `status` is "imported", "exists" or "failed".
public struct HubAppleBookImport: Decodable, Sendable, Equatable {
    public var id: String
    public var title: String?
    public var status: String
    public var bookId: String?
    public var slug: String?
    public var error: String?

    public var succeeded: Bool { status != "failed" }
}
