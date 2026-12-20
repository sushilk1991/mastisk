import CoreaderKit
import Foundation
import Observation

/// One Mastisk list on screen: cache first, then a refresh, with the state decisions made by
/// `HubScreenState` in the core.
@MainActor
@Observable
final class HubListModel<Value: Sendable & Equatable> {
    private(set) var state = HubScreenState<Value>()
    private let cached: @Sendable () async -> HubSnapshot<Value>?
    private let refresh: @Sendable () async throws -> HubSnapshot<Value>

    init(cached: @escaping @Sendable () async -> HubSnapshot<Value>?,
         refresh: @escaping @Sendable () async throws -> HubSnapshot<Value>) {
        self.cached = cached
        self.refresh = refresh
    }

    /// Shows what is saved, so the screen is never blank while the network answers.
    func showCache() async {
        state.reduce(.cacheRead(await cached()))
    }

    func reload() async {
        state.reduce(.cacheRead(await cached()))
        state.reduce(.refreshStarted)
        do {
            state.reduce(.refreshed(try await refresh()))
        } catch is CancellationError {
            state.reduce(.refreshCancelled)
        } catch {
            state.reduce(.refreshFailed(HubErrorText.message(for: error)))
        }
    }

    /// Tab and segment switches come back often; going to the network each time would be
    /// slow and wasteful, so a screen refreshed within `maxAge` is left alone.
    func loadIfStale(maxAge: TimeInterval = 60) async {
        if state.value == nil || state.error != nil || state.isOffline {
            await reload()
        } else if let fetched = state.fetchedAt, Date().timeIntervalSince(fetched) > maxAge {
            await reload()
        }
    }

    /// After this phone wrote something, or a background sync finished.
    func showCurrent() async {
        state.reduce(.localChange(await cached()))
    }
}

/// The lists the Hub screens share, built once per Mastisk.
@MainActor
@Observable
final class HubScreens {
    @ObservationIgnored let hub: HubStore
    let digest: HubListModel<HubDigest>
    let articles: HubListModel<[HubArticleSummary]>
    /// How many pages of each kind the wiki holds, for the filter chips on Articles.
    let kindCounts: HubListModel<[HubKindCount]>
    /// The newest pages of one kind ("Concept"), made when the filter is first chosen.
    @ObservationIgnored private var kindLists: [String: HubListModel<[HubArticleSummary]>] = [:]
    let notes: HubListModel<[HubNoteRow]>
    let tasks: HubListModel<[HubTaskRow]>
    /// What Mastisk was unsure about, and captures still waiting to be sent.
    let inbox: HubListModel<[HubInboxRow]>
    let todayExtras: TodayExtras
    let journal: HubListModel<[HubJournalSummary]>
    let openQuestions: HubListModel<HubOpenQuestions>
    let suggestions: HubListModel<[HubWikiSuggestion]>
    let learning: HubListModel<HubLearning>
    let podcasts: HubListModel<[HubPodcast]>
    let roundtables: HubListModel<[HubRoundtable]>
    let projects: HubListModel<[HubProject]>
    let routines: HubListModel<[HubRoutine]>
    let people: HubListModel<[HubPerson]>
    let inventory: HubListModel<HubInventory>
    let content: HubListModel<[HubContentItem]>
    let quotes: HubListModel<[HubQuote]>
    /// Kept here so the conversation survives switching sections.
    let ask: AskSession

    init(hub: HubStore) {
        self.hub = hub
        ask = AskSession(api: hub.api)
        digest = HubListModel(cached: { await hub.cachedDigest() }, refresh: { try await hub.refreshDigest() })
        articles = HubListModel(cached: { await hub.cachedArticles() }, refresh: { try await hub.refreshArticles() })
        kindCounts = HubListModel(cached: { await hub.cachedKindCounts() }, refresh: { try await hub.refreshKindCounts() })
        notes = HubListModel(cached: { await hub.cachedNotes() }, refresh: { try await hub.refreshNotes() })
        tasks = HubListModel(cached: { await hub.cachedTasks() }, refresh: { try await hub.refreshTasks() })
        inbox = HubListModel(cached: { await hub.cachedInbox() }, refresh: { try await hub.refreshInbox() })
        todayExtras = TodayExtras(hub: hub)
        journal = HubListModel(cached: { await hub.cachedJournalList() }, refresh: { try await hub.refreshJournalList() })
        openQuestions = HubListModel(cached: { await hub.cachedOpenQuestions() }, refresh: { try await hub.refreshOpenQuestions() })
        suggestions = HubListModel(cached: { await hub.cachedWikiSuggestions() }, refresh: { try await hub.refreshWikiSuggestions() })
        learning = HubListModel(cached: { await hub.cachedLearning() }, refresh: { try await hub.refreshLearning() })
        podcasts = HubListModel(cached: { await hub.cachedPodcasts() }, refresh: { try await hub.refreshPodcasts() })
        roundtables = HubListModel(cached: { await hub.cachedRoundtables() }, refresh: { try await hub.refreshRoundtables() })
        projects = HubListModel(cached: { await hub.cachedProjects() }, refresh: { try await hub.refreshProjects() })
        routines = HubListModel(cached: { await hub.cachedRoutines() }, refresh: { try await hub.refreshRoutines() })
        people = HubListModel(cached: { await hub.cachedPeople() }, refresh: { try await hub.refreshPeople() })
        inventory = HubListModel(cached: { await hub.cachedInventory() }, refresh: { try await hub.refreshInventory() })
        content = HubListModel(cached: { await hub.cachedContent() }, refresh: { try await hub.refreshContent() })
        quotes = HubListModel(cached: { await hub.cachedQuotes() }, refresh: { try await hub.refreshQuotes() })
    }

    /// The article list for `kind` (nil: all kinds).
    func articleList(kind: String?) -> HubListModel<[HubArticleSummary]> {
        guard let kind else { return articles }
        if let made = kindLists[kind] { return made }
        let hub = hub
        let made = HubListModel(cached: { await hub.cachedArticles(kind: kind) }, refresh: { try await hub.refreshArticles(kind: kind) })
        kindLists[kind] = made
        return made
    }

    /// After an article was edited or deleted: every list that was opened, and the counts.
    func reloadArticleLists() async {
        await articles.reload()
        for list in kindLists.values { await list.reload() }
        await kindCounts.reload()
    }

    func showCurrent() async {
        await digest.showCurrent()
        await articles.showCurrent()
        await notes.showCurrent()
        await tasks.showCurrent()
        await inbox.showCurrent()
    }
}
