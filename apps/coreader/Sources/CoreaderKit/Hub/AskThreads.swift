import Foundation

/// The thread list: search, then groups by when the thread was last used.
public enum AskThreads {
    public struct Group: Sendable, Equatable, Identifiable {
        public var title: String
        public var threads: [HubConversationSummary]
        public var id: String { title }
    }

    /// Threads whose title, scope label or last message contain every word of `query`
    /// (ignoring case and accents), grouped Today, Yesterday, Previous 7 days, then by month.
    /// The input is newest first and so is each group. Threads with no date go last.
    public static func groups(_ threads: [HubConversationSummary], query: String, now: Date = Date(),
                              calendar: Calendar = .current) -> [Group] {
        let words = query.split(whereSeparator: \.isWhitespace).map { fold(String($0)) }
        let shown = threads.filter { thread in
            words.isEmpty || {
                let haystack = fold([thread.title, thread.scope?.label ?? "", thread.preview].joined(separator: " "))
                return words.allSatisfy { haystack.contains($0) }
            }()
        }
        var groups: [Group] = []
        func add(_ title: String, _ thread: HubConversationSummary) {
            if let index = groups.firstIndex(where: { $0.title == title }) {
                groups[index].threads.append(thread)
            } else {
                groups.append(Group(title: title, threads: [thread]))
            }
        }
        let today = calendar.startOfDay(for: now)
        let month = DateFormatter()
        month.calendar = calendar
        month.locale = calendar.locale ?? .current
        month.timeZone = calendar.timeZone
        month.setLocalizedDateFormatFromTemplate("MMMM yyyy")
        for thread in shown {
            guard let date = thread.updatedAt else { add("Earlier", thread); continue }
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: today).day ?? 0
            switch days {
            case ..<1: add("Today", thread)
            case 1: add("Yesterday", thread)
            case 2...7: add("Previous 7 days", thread)
            default: add(month.string(from: date), thread)
            }
        }
        return groups
    }

    /// The scope of the thread in words: "Book", "Note", "Article", "Digest".
    public static func kindName(_ kind: HubAskScope.Kind) -> String {
        switch kind {
        case .article: "Article"
        case .note: "Note"
        case .book: "Book"
        case .digest: "Digest"
        }
    }

    /// An answer's opening for a list row: Markdown marks and `[S3]` citations removed, one line.
    public static func previewText(_ markdown: String) -> String {
        var text = markdown.replacingOccurrences(of: #"\s*\[S\d+(?:,\s*S\d+)*\]"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?m)^\s*(#{1,6}|[-*>]|\d+\.)\s+"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"[*_`]{1,3}"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
