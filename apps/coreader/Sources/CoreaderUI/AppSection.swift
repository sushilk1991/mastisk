import Foundation

/// Every top-level place in the app, with its name and symbol: the one list the navigation is
/// built from on the phone (tab bar and More list), the iPad and the Mac (sidebars).
/// `SectionRouter` (iOS) and `Shell` (Mac) say what each one shows.
public enum AppSection: String, CaseIterable, Identifiable, Hashable, Sendable {
    case today, library, notebook, todos, ask, articles, notes, graph, insights, capture, settings
    case journal
    case search
    case openQuestions
    case suggestions
    case learning
    case review
    case podcasts
    case roundtables
    case projects, routines, people, inventory, content, quotes
    case threads
    /// Compact width only: the list of every section that has no tab of its own.
    case more
    /// Mac only: Mastisk's own web app, whole.
    case mastisk

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .today: "Today"
        case .library: "Library"
        case .notebook: "Notebook"
        case .todos: "To-dos"
        case .ask: "Ask"
        case .articles: "Articles"
        case .notes: "Notes"
        case .graph: "Graph"
        case .insights: "Insights"
        case .capture: "Capture"
        case .settings: "Settings"
        case .roundtables: "Roundtables"
        case .threads: "Threads"
        case .podcasts: "Podcasts"
        case .learning: "Guru"
        case .review: "Review"
        case .suggestions: "Suggestions"
        case .openQuestions: "Open questions"
        case .search: "Search"
        case .journal: "Journal"
        case .projects: "Projects"
        case .routines: "Routines"
        case .people: "People"
        case .inventory: "Inventory"
        case .content: "Content"
        case .quotes: "Quotes"
        case .more: "More"
        case .mastisk: "Mastisk web"
        }
    }

    public var symbol: String {
        switch self {
        case .today: "sun.max"
        case .library: "books.vertical"
        case .notebook: "highlighter"
        case .todos: "checklist"
        case .ask: "sparkles"
        case .articles: "doc.text"
        case .notes: "note.text"
        case .graph: "point.3.connected.trianglepath.dotted"
        case .insights: "chart.bar.xaxis"
        case .capture: "square.and.pencil"
        case .settings: "gearshape"
        case .roundtables: "bubble.left.and.bubble.right"
        case .threads: "text.quote"
        case .podcasts: "headphones"
        case .learning: "graduationcap"
        case .review: "rectangle.stack"
        case .suggestions: "lightbulb"
        case .openQuestions: "questionmark.bubble"
        case .search: "magnifyingglass"
        case .journal: "book.closed"
        case .projects: "folder"
        case .routines: "repeat.circle"
        case .people: "person.2"
        case .inventory: "shippingbox"
        case .content: "rectangle.stack"
        case .quotes: "quote.opening"
        case .more: "ellipsis"
        case .mastisk: "brain"
        }
    }

    /// Capture is a sheet over whatever is showing, not a place to be.
    public var isSheet: Bool { self == .capture }

    /// The bottom bar on iPhone: four sections and More. Everything else is under More.
    public static let tabs: [AppSection] = [.library, .notebook, .today, .ask]

    public struct Group: Identifiable, Sendable {
        public let title: String
        public let sections: [AppSection]
        public var id: String { title }

        public init(title: String, sections: [AppSection]) {
            self.title = title
            self.sections = sections
        }
    }

    /// The sidebar's groups, and the More list's (minus the sections that have a tab).
    public static let groups: [Group] = [
        Group(title: "Reading", sections: [.library, .notebook, .graph, .insights]),
        Group(title: "Mastisk", sections: [.today, .ask, .todos, .articles, .notes, .threads, .search]),
        Group(title: "Think", sections: [.journal, .openQuestions, .learning, .review]),
        Group(title: "Personal", sections: [.projects, .routines, .people, .inventory, .content, .quotes]),
        Group(title: "Explore", sections: [.suggestions, .podcasts, .roundtables]),
        Group(title: "App", sections: [.capture, .settings]),
    ]

    /// The Mac sidebar: the iPad's groups, less what the Mac shows inside another section
    /// (Search in Articles, Capture in Notes) or has no screen for (Insights, Quotes).
    public static let macGroups: [Group] = [
        Group(title: "Reading", sections: [.library, .notebook, .graph]),
        Group(title: "Mastisk", sections: [.today, .ask, .todos, .articles, .notes, .threads]),
        Group(title: "Think", sections: [.journal, .openQuestions, .learning, .review]),
        Group(title: "Personal", sections: [.projects, .routines, .people, .inventory, .content]),
        Group(title: "Explore", sections: [.suggestions, .podcasts, .roundtables]),
        Group(title: "App", sections: [.mastisk, .settings]),
    ]
}
