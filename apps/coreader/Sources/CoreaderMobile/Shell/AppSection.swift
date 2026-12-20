import Foundation

/// Every top-level place in the app, and the one list the navigation is built from: the
/// tab bar (compact width), the sidebar (regular width) and the More list read it.
/// `SectionRouter` says what each one shows.
enum AppSection: String, CaseIterable, Identifiable, Hashable {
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

    var id: String { rawValue }

    var title: String {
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
        }
    }

    var symbol: String {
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
        }
    }

    /// Capture is a sheet over whatever is showing, not a place to be.
    var isSheet: Bool { self == .capture }

    /// The bottom bar on iPhone: four sections and More. Everything else is under More.
    static let tabs: [AppSection] = [.library, .notebook, .today, .ask]

    struct Group: Identifiable {
        let title: String
        let sections: [AppSection]
        var id: String { title }
    }

    /// The sidebar's groups, and the More list's (minus the sections that have a tab).
    static let groups: [Group] = [
        Group(title: "Reading", sections: [.library, .notebook, .graph, .insights]),
        Group(title: "Mastisk", sections: [.today, .ask, .todos, .articles, .notes, .threads, .search]),
        Group(title: "Think", sections: [.journal, .openQuestions, .learning, .review]),
        Group(title: "Personal", sections: [.projects, .routines, .people, .inventory, .content, .quotes]),
        Group(title: "Explore", sections: [.suggestions, .podcasts, .roundtables]),
        Group(title: "App", sections: [.capture, .settings]),
    ]
}

/// A screen pushed on a section's stack. One `NavigationStack` per tab or detail pane holds
/// a list of these (`AppModel.paths`), so links and debug routes can set it.
enum AppRoute: Hashable {
    case book(String)
    case article(ArticleRoute)
    /// A Mastisk note, by id.
    case note(Int)
    /// The open Ask thread (`AskSession`), pushed on the Ask tab; regular width shows it in a column instead.
    case askThread
    /// A section opened from the More list.
    case section(AppSection)
    case roundtable(Int)
    case learningGoal(Int)
    case lesson(Int)
    case digestHistory
    case digestDay(String)
    case journalDay(String)
    case project(String)
    case person(String)
    case inventoryItem(String)
    case contentItem(String)
    case quote(String)
    case tweetThread(Int)
}
