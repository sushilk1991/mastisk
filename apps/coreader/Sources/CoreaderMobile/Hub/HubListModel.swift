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
    /// Kept here so the conversation survives switching sections.
    let ask: AskSession

    init(hub: HubStore) {
        self.hub = hub
        ask = AskSession(api: hub.api)
        digest = HubListModel(cached: { await hub.cachedDigest() }, refresh: { try await hub.refreshDigest() })
        articles = HubListModel(cached: { await hub.cachedArticles() }, refresh: { try await hub.refreshArticles() })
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
    }

    func showCurrent() async {
        await digest.showCurrent()
        await articles.showCurrent()
        await notes.showCurrent()
        await tasks.showCurrent()
        await inbox.showCurrent()
    }
}
