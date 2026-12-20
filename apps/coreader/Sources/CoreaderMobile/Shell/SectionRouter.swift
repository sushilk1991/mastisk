import SwiftUI

/// What each section shows. To add or replace a screen, edit its case here and nothing else:
/// the tab bar, the sidebar and the More list already list every `AppSection`.
///
/// A section's root view is plain content with its own `.navigationTitle` and toolbar. The
/// `NavigationStack` around it belongs to the shell (`RootView`), so a root never makes one.
struct SectionRouter: View {
    let section: AppSection

    var body: some View {
        switch section {
        case .today: HubPage(.today) { screens, openSync in TodayView(model: screens.digest, todos: screens.tasks, extras: screens.todayExtras, openSync: openSync) }
        case .library: LibraryView()
        case .notebook: NotebookView()
        case .todos: HubPage(.todos) { screens, openSync in TasksView(model: screens.tasks, inbox: screens.inbox, openSync: openSync) }
        case .ask: HubPage(.ask) { _, openSync in AskView(openSync: openSync) }
        case .articles: HubPage(.articles) { screens, openSync in ArticlesView(screens: screens, openSync: openSync) }
        case .notes: HubPage(.notes) { screens, openSync in HubNotesView(model: screens.notes, openSync: openSync) }
        case .graph: GraphScreen()
        case .insights: InsightsScreen()
        case .capture: CaptureView()
        case .settings: SettingsView()
        case .roundtables: HubPage(.roundtables) { screens, openSync in RoundtablesView(model: screens.roundtables, openSync: openSync) }
        case .podcasts: HubPage(.podcasts) { screens, openSync in PodcastsView(model: screens.podcasts, openSync: openSync) }
        case .learning: HubPage(.learning) { screens, openSync in LearningView(model: screens.learning, openSync: openSync) }
        case .suggestions: HubPage(.suggestions) { screens, openSync in SuggestionsView(model: screens.suggestions, openSync: openSync) }
        case .openQuestions: HubPage(.openQuestions) { screens, openSync in OpenQuestionsView(model: screens.openQuestions, openSync: openSync) }
        case .search: HubPage(.search) { _, _ in SearchView() }
        case .journal: HubPage(.journal) { screens, openSync in JournalView(model: screens.journal, openSync: openSync) }
        case .threads: HubPage(.threads) { _, _ in ThreadsView() }
        case .more: MoreView()
        }
    }
}

/// What a pushed `AppRoute` shows. Add a case here with the route.
struct RouteDestination: View {
    let route: AppRoute

    var body: some View {
        switch route {
        case .book(let id): BookDetailView(bookID: id)
        case .article(let route): ArticleScreen(route: route)
        case .askThread: AskThreadView()
        case .section(let section): SectionRouter(section: section)
        case .roundtable(let id): RoundtableDetailView(id: id)
        case .learningGoal(let id): LearningGoalView(id: id)
        case .digestHistory: DigestHistoryView()
        case .digestDay(let day): DigestDayView(day: day)
        case .journalDay(let day): JournalDayScreen(day: day)
        case .tweetThread(let id): ThreadDraftView(id: id)
        }
    }
}
