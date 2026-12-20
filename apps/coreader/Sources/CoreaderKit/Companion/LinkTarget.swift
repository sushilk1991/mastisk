import Foundation

/// Where a link in an Ask answer, or one of its sources, leads inside the phone app.
public enum LinkTarget: Sendable, Equatable {
    /// `coreader://open?...`: a book, at an annotation or place.
    case book(URL)
    /// A web page, shown in the in-app browser.
    case web(URL)
    /// `mailto:`; the system opens it.
    case mail(URL)
    /// A Mastisk article, by id (`/a/<id>`), with the name the link gave it (`?title=`) for
    /// showing while the page loads.
    case article(String, title: String? = nil)
    /// A Mastisk note, by id (`/notes/<id>`).
    case note(Int)

    /// nil for anything else (another app's scheme, a path that is not an article). Book and
    /// answer text is untrusted, so only these destinations are ever followed.
    public static func parse(_ text: String) -> LinkTarget? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("/a/") {
            let id = String(text.dropFirst(3)).split(whereSeparator: { "?#".contains($0) }).first.map(String.init) ?? ""
            let decoded = id.removingPercentEncoding ?? id
            guard !decoded.isEmpty, !decoded.contains("/") else { return nil }
            let title = URLComponents(string: text)?.queryItems?.first { $0.name == "title" }?.value
            return .article(decoded, title: title?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty)
        }
        if text.hasPrefix("/notes/") {
            let id = String(text.dropFirst(7)).split(whereSeparator: { "?#".contains($0) }).first.flatMap { Int($0) }
            return id.map(LinkTarget.note)
        }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased() else { return nil }
        switch scheme {
        case "coreader": return DeepLink(url: url) == nil ? nil : .book(url)
        case "http", "https": return url.host?.isEmpty == false ? .web(url) : nil
        case "mailto": return .mail(url)
        default: return nil
        }
    }
}
