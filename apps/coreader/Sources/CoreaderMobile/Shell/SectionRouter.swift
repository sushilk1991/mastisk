import CoreaderUI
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
        case .today: HubPage(.today) { screens, openSync in TodayView(model: screens.digest, todos: screens.tasks, extras: screens.todayExtras, routines: screens.routines, openSync: openSync) }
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
        case .learning: HubPage(.learning) { screens, openSync in GuruHomeView(model: screens.learning, openSync: openSync) }
        case .review: ReviewDeckView()
        case .suggestions: HubPage(.suggestions) { screens, openSync in SuggestionsView(model: screens.suggestions, openSync: openSync) }
        case .openQuestions: HubPage(.openQuestions) { _, _ in QuestionDeckView() }
        case .search: HubPage(.search) { _, _ in SearchView() }
        case .journal: HubPage(.journal) { screens, openSync in JournalView(model: screens.journal, openSync: openSync) }
        case .projects: HubPage(.projects) { screens, openSync in ProjectsView(model: screens.projects, openSync: openSync) }
        case .routines: HubPage(.routines) { screens, openSync in RoutinesView(model: screens.routines, openSync: openSync) }
        case .people: HubPage(.people) { screens, openSync in PeopleView(model: screens.people, openSync: openSync) }
        case .inventory: HubPage(.inventory) { screens, openSync in InventoryView(model: screens.inventory, openSync: openSync) }
        case .content: HubPage(.content) { screens, openSync in ContentPipelineView(model: screens.content, openSync: openSync) }
        case .quotes: HubPage(.quotes) { screens, openSync in QuotesView(model: screens.quotes, openSync: openSync) }
        case .threads: HubPage(.threads) { _, _ in ThreadsView() }
        case .more, .mastisk: MoreView()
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
        case .note(let id): HubNoteScreen(id: id)
        case .askThread: AskThreadView()
        case .section(let section): SectionRouter(section: section)
        case .roundtable(let id): RoundtableDetailView(id: id)
        case .learningGoal(let id): LearningGoalView(id: id)
        case .lesson(let id): LessonReaderView(id: id)
        case .digestHistory: DigestHistoryView()
        case .digestDay(let day): DigestDayView(day: day)
        case .journalDay(let day): JournalDayScreen(day: day)
        case .project(let slug): ProjectDetailView(slug: slug)
        case .person(let slug): PersonDetailView(slug: slug)
        case .inventoryItem(let id): InventoryItemView(id: id)
        case .contentItem(let slug): ContentItemView(slug: slug)
        case .quote(let id): QuoteDetailView(id: id)
        case .tweetThread(let id): ThreadDraftView(id: id)
        }
    }
}
