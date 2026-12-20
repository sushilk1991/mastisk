import Foundation

/// What `GET /api/library/apple-books` answers: the books, and the name of the Mac they are on
/// (nil from a Mastisk that does not say).
public struct HubAppleBookList: Decodable, Sendable, Equatable {
    public var books: [HubAppleBook]
    public var mac: String?

    public init(books: [HubAppleBook], mac: String? = nil) {
        self.books = books
        self.mac = mac
    }
}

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
    /// False: the file is in iCloud and not on the Mac yet; importing fetches it first, which
    /// can take a while. Older Mastisk versions do not say, and the book counts as downloaded.
    public var downloaded: Bool
    /// The book's id in the library, when imported.
    public var bookId: String?

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        author = try c.decode(String.self, forKey: .author)
        format = try c.decode(String.self, forKey: .format)
        size = try c.decodeIfPresent(Int64.self, forKey: .size)
        imported = try c.decode(Bool.self, forKey: .imported)
        downloaded = try c.decodeIfPresent(Bool.self, forKey: .downloaded) ?? true
        bookId = try c.decodeIfPresent(String.self, forKey: .bookId)
    }

    private enum CodingKeys: String, CodingKey { case id, title, author, format, size, imported, downloaded, bookId }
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
