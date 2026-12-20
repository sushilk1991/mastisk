import Foundation

/// A list as the screen should draw it.
public struct HubSnapshot<Value: Sendable & Equatable>: Sendable, Equatable {
    public var value: Value
    /// When Mastisk last supplied this data; nil when only queued changes exist and nothing
    /// has ever been fetched.
    public var fetchedAt: Date?
    /// True when Mastisk could not be reached and `value` comes from the cache: show
    /// "Offline, showing data from <fetchedAt>".
    public var isOffline: Bool

    public init(value: Value, fetchedAt: Date?, isOffline: Bool) {
        self.value = value
        self.fetchedAt = fetchedAt
        self.isOffline = isOffline
    }
}

/// A note row: one from Mastisk, or one the person wrote that is still waiting to be sent.
public struct HubNoteRow: Sendable, Equatable, Identifiable {
    public var id: String
    /// Text to show: the queued text, or Mastisk's summary of the note.
    public var text: String
    /// nil while the row is pending.
    public var note: HubNote?
    public var isPending: Bool
}

/// A task row with queued changes already applied. A task created offline has the uid
/// `pending-<operation id>` and cannot be changed until it has been sent.
public struct HubTaskRow: Sendable, Equatable, Identifiable {
    public var task: HubTask
    /// A change to this task is queued.
    public var isPending: Bool
    /// When Mastisk will remind the person of it (a hand-set one wins over the one made from
    /// the due time); nil when none is pending.
    public var reminder: HubReminder?
    public var id: String { task.uid }
    public init(task: HubTask, isPending: Bool, reminder: HubReminder? = nil) {
        self.task = task
        self.isPending = isPending
        self.reminder = reminder
    }
}

/// A line of the Inbox at the top of To-dos: something Mastisk was unsure about, or a
/// capture still waiting on this phone to be sent (Mastisk decides what that is once it arrives).
public struct HubInboxRow: Sendable, Equatable, Identifiable {
    public var id: String
    public var text: String
    /// Mastisk's unsure item; nil while the capture is pending.
    public var item: HubTriageItem?
    /// The operation id of a capture waiting to be sent.
    public var pendingOperationID: String?
    /// What the person asked for, if they chose a kind or a date.
    public var requestedKind: HubCaptureKind?
    public var requestedDue: String?
    public var isPending: Bool { pendingOperationID != nil }
}

/// What a capture came to.
public enum HubCaptureOutcome: Sendable, Equatable {
    /// Mastisk filed it. The result is empty when the answer was lost (a sync sent it first).
    case filed(HubCaptureResult)
    /// Saved on this phone and sent when Mastisk can be reached.
    case queued(operationID: String)
    case rejected(status: Int, message: String)
}

/// What happened to a write.
public enum HubWriteOutcome: Sendable, Equatable {
    /// Mastisk has it.
    case done
    /// Saved on this device and will go out on the next sync. Show it as pending.
    case queued(operationID: String)
    /// Mastisk refused it (4xx). It stays in `failedOperations()` until retried or discarded.
    case rejected(status: Int, message: String)
}

public struct HubStatus: Sendable, Equatable {
    /// nil until Mastisk has been tried.
    public var isReachable: Bool?
    public var pendingCount: Int
    public var failedCount: Int
    /// The last time a refresh or flush got through, in this run of the app.
    public var lastSync: Date?
    /// Set when the queue file was unreadable at start: the copy kept for inspection.
    public var outboxRecoveredFrom: URL?
}

/// What the Mac and iPhone screens hold. Reads come from the cache first and refresh from
/// Mastisk; writes go to the server when it is reachable and otherwise wait in the outbox.
/// Both overlay the outbox on top of what the server last said, so the person sees their own
/// changes at once.
///
/// Searching, asking and opening one article, note or journal day need the server and are
/// not cached: use `api` for them.
public actor HubStore {
    public nonisolated let api: MastiskAPI
    private let cache: HubCache
    private let outbox: HubOutbox
    private let now: @Sendable () -> Date
    private var reachable: Bool?
    private var lastSync: Date?

    public init(api: MastiskAPI, cache: HubCache, outbox: HubOutbox, now: @escaping @Sendable () -> Date = { Date() }) {
        self.api = api
        self.cache = cache
        self.outbox = outbox
        self.now = now
    }

    /// One cache and one queue per Mastisk: give each server its own `cacheDirectory`.
    public init(transport: any HubTransport, cacheDirectory: URL, outboxFile: URL) throws {
        self.init(api: MastiskAPI(transport: transport), cache: HubCache(directory: cacheDirectory), outbox: try HubOutbox(fileURL: outboxFile))
    }

    // MARK: Reads

    public func cachedDigest() -> HubSnapshot<HubDigest>? { cached("digest") }
    public func refreshDigest() async throws -> HubSnapshot<HubDigest> {
        try await refreshed("digest") { try await api.digest() }
    }

    /// The newest articles, all kinds (`kind` nil) or one kind ("Concept", "Entity", ...). The
    /// wiki holds tens of thousands, so each list is the newest page of its kind.
    public func cachedArticles(kind: String? = nil) -> HubSnapshot<[HubArticleSummary]>? { cached(Self.articlesKey(kind)) }
    public func refreshArticles(kind: String? = nil) async throws -> HubSnapshot<[HubArticleSummary]> {
        try await refreshed(Self.articlesKey(kind)) { try await api.articles(kind: kind) }
    }
    private static func articlesKey(_ kind: String?) -> String { kind.map { "articles:\($0)" } ?? "articles" }

    /// How many articles of each kind the wiki holds (the web sidebar's counts).
    public func cachedKindCounts() -> HubSnapshot<[HubKindCount]>? { cached("kindcounts") }
    public func refreshKindCounts() async throws -> HubSnapshot<[HubKindCount]> {
        try await refreshed("kindcounts") { try await api.articleKindCounts() }
    }

    /// Saves an edit of an article. Never queued and never answered from the cache: an edit
    /// made against a version that has since changed must be seen as a conflict (409), so
    /// this needs Mastisk now.
    public func saveArticle(id: String, title: String, bodyMarkdown: String, baseUpdatedAt: String, baseBodyMarkdown: String) async throws -> HubArticle {
        let saved = try await api.updateArticle(id: id, title: title, bodyMarkdown: bodyMarkdown, baseUpdatedAt: baseUpdatedAt, baseBodyMarkdown: baseBodyMarkdown)
        if let body = try? JSONEncoder().encode(saved) { cache.write(Self.articleKey(id), body: body) }
        reachable = true
        return saved
    }

    /// Deletes an article on Mastisk (needs it now, like `saveArticle`) and forgets the copy
    /// saved here; lists drop it when they next refresh.
    public func deleteArticle(id: String) async throws {
        try await api.deleteArticle(id: id)
        cache.remove(Self.articleKey(id))
        reachable = true
    }

    /// One cached copy per article, so a story opened (or prefetched) once reads offline.
    public func cachedArticle(id: String) -> HubSnapshot<HubArticle>? { cached(Self.articleKey(id)) }
    public func refreshArticle(id: String) async throws -> HubSnapshot<HubArticle> {
        try await refreshed(Self.articleKey(id)) { try await api.article(id: id) }
    }

    /// The wiki graph as the server sent it (`GraphData(compactJSON:)` reads it). Kept as
    /// bytes: decoding tens of thousands of nodes does not belong inside this actor.
    public func cachedGraphData() -> HubSnapshot<Data>? {
        guard let entry = cache.read("graph") else { return nil }
        return HubSnapshot(value: entry.body, fetchedAt: entry.fetchedAt, isOffline: reachable == false)
    }
    public func refreshGraphData() async throws -> HubSnapshot<Data> {
        do {
            let body = try await api.graphCompactData()
            cache.write("graph", body: body)
            reachable = true
            let at = now()
            lastSync = at
            return HubSnapshot(value: body, fetchedAt: at, isOffline: false)
        } catch HubError.unreachable(let why) {
            reachable = false
            guard let old = cachedGraphData() else { throw HubError.unreachable(why) }
            return old
        } catch {
            reachable = true
            throw error
        }
    }

    public func cachedGrowth() -> HubSnapshot<HubGrowth>? { cached("growth") }
    public func refreshGrowth() async throws -> HubSnapshot<HubGrowth> {
        try await refreshed("growth") { try await api.growth() }
    }

    public func cachedJournalDay(_ day: String) -> HubSnapshot<HubJournalDay>? { cached("journal:\(day)") }
    public func refreshJournalDay(_ day: String) async throws -> HubSnapshot<HubJournalDay> {
        try await refreshed("journal:\(day)") { try await api.journalDay(day) }
    }

    /// Fetches the articles behind the first `limit` threads of the cached digest that are not
    /// cached yet, so today's reading list works offline. Call it after `refreshDigest()`.
    /// Stops quietly when Mastisk cannot be reached; an article that fails for any other
    /// reason (say, deleted since the digest was made) is skipped. Returns how many it stored.
    @discardableResult
    public func prefetchDigestArticles(limit: Int = 12) async -> Int {
        guard let digest = cachedDigest()?.value else { return 0 }
        var stored = 0
        for thread in digest.threads.prefix(max(limit, 0)) where cachedArticle(id: thread.articleID) == nil {
            if Task.isCancelled { break }
            do {
                _ = try await refreshArticle(id: thread.articleID)
                stored += 1
            } catch HubError.unreachable {
                break
            } catch {
                continue
            }
        }
        if stored > 0 { cache.prune(keepingNewest: Self.articlesKept, keysWithPrefix: Self.articleKey("")) }
        return stored
    }

    private static let articlesKept = 200
    private static func articleKey(_ id: String) -> String { "article:\(id)" }

    public func cachedNotes() async -> HubSnapshot<[HubNoteRow]>? {
        let found: HubSnapshot<[HubNote]>? = cached("notes")
        return await overlaid(found, noteRows)
    }
    public func refreshNotes() async throws -> HubSnapshot<[HubNoteRow]> {
        let fetched = try await refreshed("notes") { try await api.notes() }
        return await overlaid(fetched, noteRows)!
    }

    public func cachedTasks() async -> HubSnapshot<[HubTaskRow]>? {
        let found: HubSnapshot<[HubTask]>? = cached("tasks")
        return await overlaid(found, taskRows)
    }
    /// Every task, done ones included: a screen filters on `task.checked`. Reminders come
    /// with them; tasks still load when the reminders cannot.
    public func refreshTasks() async throws -> HubSnapshot<[HubTaskRow]> {
        let fetched = try await refreshed("tasks") { try await api.tasks() }
        if !fetched.isOffline { _ = try? await refreshed("reminders") { try await api.reminders() } }
        return await overlaid(fetched, taskRows)!
    }

    public func cachedInbox() async -> HubSnapshot<[HubInboxRow]>? {
        let found: HubSnapshot<[HubTriageItem]>? = cached("triage")
        return await overlaid(found, inboxRows)
    }
    /// What Mastisk was unsure about, with captures still waiting on this phone on top.
    public func refreshInbox() async throws -> HubSnapshot<[HubInboxRow]> {
        let fetched = try await refreshed("triage") { try await api.triage() }
        return await overlaid(fetched, inboxRows)!
    }

    // MARK: Writes

    public func addNote(_ text: String) async throws -> HubWriteOutcome {
        try await submit(.createNote(text: text))
    }

    /// Saves `text` as a note in reply to one open question of a page.
    public func answerQuestion(articleID: String, heading: String, questionHTML: String, text: String) async throws -> HubWriteOutcome {
        try await submit(.answerQuestion(articleID: articleID, heading: heading, questionHTML: questionHTML, text: text))
    }

    public func quickCapture(_ text: String) async throws -> HubWriteOutcome {
        try await submit(.quickCapture(text: text, ts: captureTimestamp()))
    }

    /// Files a capture. With a `kind` (and, for a to-do, a `due` day or time) Mastisk obeys; with
    /// neither it decides, and may park it in the Inbox when unsure.
    public func capture(_ text: String, as kind: HubCaptureKind?, due: String?) async throws -> HubCaptureOutcome {
        let ts = captureTimestamp()
        let operation = HubOperation(kind == nil && due == nil ? .quickCapture(text: text, ts: ts)
                                                             : .captureAs(text: text, ts: ts, kind: kind, due: due), createdAt: now())
        switch try await submit(operation) {
        case .done: return .filed(await outbox.takeCaptureResult(id: operation.id) ?? HubCaptureResult())
        case .queued(let id): return .queued(operationID: id)
        case .rejected(let status, let message): return .rejected(status: status, message: message)
        }
    }

    /// Files an Inbox item (or a capture just made) as `target`.
    public func reclassify(itemID: String, to target: HubTriageTarget) async throws -> HubWriteOutcome {
        try await submit(.reclassify(itemID: itemID, target: target))
    }

    /// Sets, moves or (with nil) removes the reminder of a to-do.
    public func setTaskReminder(uid: String, title: String, fireAt: String?) async throws -> HubWriteOutcome {
        try await submit(.setTaskReminder(uid: uid, title: title, fireAt: fireAt))
    }

    private func captureTimestamp() -> String {
        Date.ISO8601FormatStyle(timeZoneSeparator: .colon, timeZone: .current).format(now())
    }

    public func addTask(_ draft: HubTaskDraft) async throws -> HubWriteOutcome {
        try await submit(.createTask(draft))
    }

    public func setTaskChecked(uid: String, _ checked: Bool) async throws -> HubWriteOutcome {
        try await submit(.setTaskChecked(uid: uid, checked: checked))
    }

    public func patchTask(uid: String, _ patch: HubTaskPatch) async throws -> HubWriteOutcome {
        try await submit(.patchTask(uid: uid, patch: patch))
    }

    public func deleteNote(id: Int) async throws -> HubWriteOutcome {
        try await submit(.deleteNote(id: id))
    }

    public func setArticlePinned(id: String, _ pinned: Bool) async throws -> HubWriteOutcome {
        try await submit(.pinArticle(id: id, pinned: pinned))
    }

    // MARK: Sync

    /// Sends what is queued, then refreshes every list. Skips the refresh when Mastisk is
    /// unreachable, since it would only repeat the failure.
    @discardableResult
    public func syncNow() async -> HubStatus {
        let flushed = await flush()
        if case .unreachable? = flushed.stopped { return await status() }
        _ = try? await refreshDigest()
        _ = try? await refreshNotes()
        _ = try? await refreshTasks()
        _ = try? await refreshInbox()
        _ = try? await refreshArticles()
        return await status()
    }

    public func status() async -> HubStatus {
        HubStatus(isReachable: reachable, pendingCount: await outbox.pending.count, failedCount: await outbox.failed.count,
                  lastSync: lastSync, outboxRecoveredFrom: outbox.unreadableBackup)
    }

    public func failedOperations() async -> [HubFailedOperation] { await outbox.failed }
    public func pendingOperations() async -> [HubOperation] { await outbox.pending }
    public func retry(operationID: String) async throws { try await outbox.retry(id: operationID) }
    public func discard(operationID: String) async throws { try await outbox.discard(id: operationID) }

    // MARK: Writes, in detail

    /// Every write is saved to the queue first and then sent. That keeps order (a new write
    /// never overtakes an older queued one for the same task), and a crash cannot lose it.
    /// When the server is already known to be down the send is skipped, so a write does not
    /// wait out a timeout before the person sees it as queued.
    private func submit(_ kind: HubOperation.Kind) async throws -> HubWriteOutcome {
        try await submit(HubOperation(kind, createdAt: now()))
    }

    private func submit(_ operation: HubOperation) async throws -> HubWriteOutcome {
        try await outbox.enqueue(operation)
        if reachable != false {
            let result = await flush()
            if result.sent > 0 { await refreshLists(touchedBy: operation.kind) }
        }
        if let failure = await outbox.failed.first(where: { $0.id == operation.id }) {
            return .rejected(status: failure.status, message: failure.message)
        }
        return await outbox.pending.contains { $0.id == operation.id } ? .queued(operationID: operation.id) : .done
    }

    private func flush() async -> HubFlushResult {
        let result = await outbox.flush(using: api)
        // Only an exchange with the server says anything about it. An empty queue sends
        // nothing, so it must not mark Mastisk reachable or move the last-sync time.
        let answered = result.sent > 0 || result.movedToFailed > 0
        switch result.stopped {
        case .unreachable?: reachable = false
        case .serverTrouble?, .badResponse?: reachable = true
        case .cancelled?, .saveFailed?: if answered { reachable = true }
        case nil:
            if answered {
                reachable = true
                lastSync = now()
            }
        }
        return result
    }

    /// After a write goes through, the cached list lacks it and the pending row is gone, so
    /// refresh what it touched or it would vanish from the screen until the next sync.
    private func refreshLists(touchedBy kind: HubOperation.Kind) async {
        switch kind {
        case .createNote, .answerQuestion, .deleteNote: _ = try? await refreshNotes()
        case .quickCapture, .captureAs, .reclassify:
            _ = try? await refreshNotes(); _ = try? await refreshTasks(); _ = try? await refreshInbox()
        case .createTask, .setTaskChecked, .patchTask, .setTaskReminder: _ = try? await refreshTasks()
        case .pinArticle: break
        }
    }

    // MARK: Cache and overlay

    /// `isOffline` here means the last attempt to reach Mastisk failed, which is all a cache
    /// read can know.
    func cached<T: Codable & Sendable & Equatable>(_ key: String) -> HubSnapshot<T>? {
        guard let entry = cache.read(key) else { return nil }
        guard let value = try? JSONDecoder().decode(T.self, from: entry.body) else {
            cache.remove(key)
            return nil
        }
        return HubSnapshot(value: value, fetchedAt: entry.fetchedAt, isOffline: reachable == false)
    }

    /// Fetches, caches and returns. If Mastisk cannot be reached, returns the cache instead
    /// (flagged offline), or throws when there is none. Any other failure throws: the
    /// server answered, and pretending otherwise would hide a real problem.
    func refreshed<T: Codable & Sendable & Equatable>(_ key: String, fetch: () async throws -> T) async throws -> HubSnapshot<T> {
        do {
            let value = try await fetch()
            let at = now()
            if let body = try? JSONEncoder().encode(value) { cache.write(key, body: body) }
            reachable = true
            lastSync = at
            return HubSnapshot(value: value, fetchedAt: at, isOffline: false)
        } catch HubError.unreachable(let why) {
            reachable = false
            guard let old: HubSnapshot<T> = cached(key) else { throw HubError.unreachable(why) }
            return old
        } catch {
            reachable = true
            throw error
        }
    }

    /// Puts queued writes on top of what the server last said. With nothing cached and
    /// nothing queued there is nothing to show, so the result is nil.
    private func overlaid<S: Sendable & Equatable, R: Sendable & Equatable>(
        _ found: HubSnapshot<[S]>?, _ rows: ([S], [HubOperation]) -> [R]
    ) async -> HubSnapshot<[R]>? {
        let result = rows(found?.value ?? [], await outbox.pending)
        if found == nil && result.isEmpty { return nil }
        return HubSnapshot(value: result, fetchedAt: found?.fetchedAt, isOffline: found?.isOffline ?? (reachable == false))
    }

    /// Queued notes and captures first (newest on top), and notes queued for deletion hidden.
    private func noteRows(_ notes: [HubNote], _ queue: [HubOperation]) -> [HubNoteRow] {
        var rows: [HubNoteRow] = []
        var deleted: Set<Int> = []
        for operation in queue {
            switch operation.kind {
            case .createNote(let text), .quickCapture(let text, _), .answerQuestion(_, _, _, let text):
                rows.insert(HubNoteRow(id: "pending-\(operation.id)", text: text, note: nil, isPending: true), at: 0)
            case .deleteNote(let id): deleted.insert(id)
            default: break
            }
        }
        return rows + notes.filter { !deleted.contains($0.id) }.map {
            HubNoteRow(id: "note-\($0.id)", text: $0.summary ?? $0.slug ?? "", note: $0, isPending: false)
        }
    }

    /// Queued check/uncheck and edits applied in order to the tasks they name, and tasks
    /// created offline on top.
    private func taskRows(_ tasks: [HubTask], _ queue: [HubOperation]) -> [HubTaskRow] {
        let reminders: [HubReminder] = cached("reminders")?.value ?? []
        var rows = tasks.map { task in
            let own = reminders.filter { $0.entityType == "task" && $0.entityID == task.uid && $0.status == "pending" }
            // A reminder set by hand beats the one made from the due time.
            let chosen = own.first { $0.kind == "custom" } ?? own.min { $0.fireAt < $1.fireAt }
            return HubTaskRow(task: task, isPending: false, reminder: chosen)
        }
        var created: [HubTaskRow] = []
        func edit(_ uid: String, _ change: (inout HubTask) -> Void) {
            guard let index = rows.firstIndex(where: { $0.task.uid == uid }) else { return }
            change(&rows[index].task)
            rows[index].isPending = true
        }
        func apply(_ field: HubFieldChange<String>?, _ set: (String?) -> Void) {
            switch field {
            case nil: break
            case .clear?: set(nil)
            case .set(let value)?: set(value)
            }
        }
        for operation in queue {
            switch operation.kind {
            case .createTask(let draft):
                let task = HubTask(uid: "pending-\(operation.id)", text: draft.text, due: draft.due, scheduled: draft.scheduled,
                                   priority: draft.priority, project: draft.project, recurrence: draft.recurrence, tags: draft.tags, links: draft.links)
                created.insert(HubTaskRow(task: task, isPending: true), at: 0)
            case .setTaskChecked(let uid, let checked):
                edit(uid) { $0.checked = checked; $0.status = checked ? "done" : "open" }
            case .patchTask(let uid, let patch):
                edit(uid) { task in
                    if let text = patch.text { task.text = text }
                    if let tags = patch.tags { task.tags = tags }
                    apply(patch.due) { task.due = $0 }
                    apply(patch.scheduled) { task.scheduled = $0 }
                    apply(patch.recurrence) { task.recurrence = $0 }
                    apply(patch.priority) { task.priority = $0 }
                }
            case .setTaskReminder(let uid, _, let fireAt):
                guard let index = rows.firstIndex(where: { $0.task.uid == uid }) else { break }
                rows[index].reminder = fireAt.map { HubReminder(id: -1, entityType: "task", entityID: uid, fireAt: $0) }
                rows[index].isPending = true
            default: break
            }
        }
        return created + rows
    }

    /// Captures waiting to be sent first (newest on top), then what Mastisk was unsure about,
    /// minus what the person has already filed (queued).
    private func inboxRows(_ items: [HubTriageItem], _ queue: [HubOperation]) -> [HubInboxRow] {
        var pending: [HubInboxRow] = []
        var filed: Set<String> = []
        for operation in queue {
            switch operation.kind {
            case .quickCapture(let text, _):
                pending.insert(HubInboxRow(id: "pending-\(operation.id)", text: text, pendingOperationID: operation.id), at: 0)
            case .captureAs(let text, _, let kind, let due):
                pending.insert(HubInboxRow(id: "pending-\(operation.id)", text: text, pendingOperationID: operation.id,
                                           requestedKind: kind, requestedDue: due), at: 0)
            case .reclassify(let itemID, _): filed.insert(itemID)
            default: break
            }
        }
        return pending + items.filter { !filed.contains($0.id) }.map { HubInboxRow(id: $0.id, text: $0.originalText, item: $0) }
    }
}
