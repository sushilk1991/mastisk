import Foundation

// What the phone's Mastisk screens need to decide, kept out of the views: what state a list
// is in, which banners go above it, and how a queued operation reads. Views only draw this.

// MARK: Age and banners

public enum HubAge {
    /// "just now", "5 min ago", "3 h ago", "2 d ago"; past a month the date itself.
    public static func text(since date: Date, now: Date) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "just now" }
        if seconds < 3600 { return "\(Int(seconds / 60)) min ago" }
        if seconds < 86_400 { return "\(Int(seconds / 3600)) h ago" }
        if seconds < 30 * 86_400 { return "\(Int(seconds / 86_400)) d ago" }
        return "on " + ISODate.string(date).prefix(10)
    }
}

/// A strip above a Mastisk screen.
public enum HubBanner: Sendable, Equatable {
    /// Mastisk could not be reached: the screen shows what was fetched last, at `since`.
    case offline(since: Date?)
    /// Changes made here that Mastisk has not confirmed.
    case pending(Int)
    /// Changes Mastisk refused; they wait in the Sync screen for a decision.
    case failed(Int)
    /// The queue file could not be read at start; a copy was kept.
    case queueRecovered

    public func text(now: Date) -> String {
        switch self {
        case .offline(let since?): "Offline. Showing data from \(HubAge.text(since: since, now: now))."
        case .offline(nil): "Offline. Nothing has been downloaded from Mastisk yet. Changes made here are saved on this phone."
        case .pending(let n): n == 1 ? "1 change waiting to send." : "\(n) changes waiting to send."
        case .failed(let n): n == 1 ? "1 change was refused. Open Sync to retry or discard it." : "\(n) changes were refused. Open Sync to retry or discard them."
        case .queueRecovered: "The list of waiting changes could not be read. A copy was kept; open Sync."
        }
    }

    /// Refused and unreadable queues need the person; the rest is information.
    public var needsAttention: Bool {
        switch self {
        case .failed, .queueRecovered: true
        case .offline, .pending: false
        }
    }

    /// Banners for a screen: offline when its data is the cached copy or Mastisk is known to
    /// be down, then the queue counts. Pending is not repeated on screens that show their
    /// own pending rows, which pass `showsPending: false`.
    public static func make(isOffline: Bool, fetchedAt: Date?, status: HubStatus?, showsPending: Bool = true) -> [HubBanner] {
        var banners: [HubBanner] = []
        if isOffline || status?.isReachable == false { banners.append(.offline(since: fetchedAt)) }
        if let status {
            if showsPending, status.pendingCount > 0 { banners.append(.pending(status.pendingCount)) }
            if status.failedCount > 0 { banners.append(.failed(status.failedCount)) }
            if status.outboxRecoveredFrom != nil { banners.append(.queueRecovered) }
        }
        return banners
    }
}

// MARK: List state

/// One Mastisk list as a screen holds it: the last value, whether it is the cached copy,
/// whether a refresh is running, and why the last one failed.
public struct HubScreenState<Value: Sendable & Equatable>: Sendable, Equatable {
    public enum Event: Sendable, Equatable {
        /// What the cache held when the screen opened (nil: nothing yet).
        case cacheRead(HubSnapshot<Value>?)
        /// The store's current copy after something other than this screen's own refresh
        /// changed it (this phone wrote something, or a background sync landed). Always
        /// applies, and leaves refreshing alone.
        case localChange(HubSnapshot<Value>?)
        /// The screen went away mid-refresh: not a failure, just no longer refreshing.
        case refreshCancelled
        case refreshStarted
        /// The store's answer. When Mastisk is unreachable the store answers with its cache,
        /// flagged offline, so this covers both.
        case refreshed(HubSnapshot<Value>)
        /// A failure that is not "offline": the server answered with trouble, or there is
        /// nothing cached to fall back on.
        case refreshFailed(String)
    }

    public enum Phase: Sendable, Equatable {
        case loading
        case content
        /// Nothing to show and the last try failed.
        case failed(String)
    }

    public private(set) var value: Value?
    public private(set) var fetchedAt: Date?
    public private(set) var isOffline = false
    public private(set) var isRefreshing = false
    /// The last refresh's failure, kept beside content so a screen can show both.
    public private(set) var error: String?
    private var attempted = false

    public init() {}

    public var phase: Phase {
        if value != nil { return .content }
        if let error, !isRefreshing { return .failed(error) }
        return .loading
    }

    public mutating func reduce(_ event: Event) {
        switch event {
        case .cacheRead(let snapshot):
            // A cache read must not undo a refresh that already landed.
            guard !attempted || value == nil, let snapshot else { return }
            value = snapshot.value
            fetchedAt = snapshot.fetchedAt
            isOffline = snapshot.isOffline
        case .localChange(let snapshot):
            guard let snapshot else { return }
            value = snapshot.value
            fetchedAt = snapshot.fetchedAt ?? fetchedAt
            isOffline = snapshot.isOffline
        case .refreshStarted:
            isRefreshing = true
            error = nil
        case .refreshed(let snapshot):
            attempted = true
            isRefreshing = false
            error = nil
            value = snapshot.value
            fetchedAt = snapshot.fetchedAt
            isOffline = snapshot.isOffline
        case .refreshCancelled:
            isRefreshing = false
        case .refreshFailed(let message):
            attempted = true
            isRefreshing = false
            error = message
        }
    }

    public func banners(status: HubStatus?, showsPending: Bool = true) -> [HubBanner] {
        HubBanner.make(isOffline: isOffline, fetchedAt: fetchedAt, status: status, showsPending: showsPending)
    }
}

public enum HubErrorText {
    public static func message(for error: Error) -> String {
        guard let error = error as? HubError else { return error.localizedDescription }
        switch error {
        case .unreachable: return "Mastisk cannot be reached. Is Tailscale on and your Mac awake?"
        case .http(let status, let message): return "Mastisk answered \(status): \(message)"
        case .badResponse: return "Mastisk sent something this app does not understand."
        }
    }
}

// MARK: Digest, articles, notes, tasks

public struct DigestThreadRow: Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var preview: String
    public var detail: String
}

public enum HubRows {
    public static func digestThreads(_ digest: HubDigest) -> [DigestThreadRow] {
        digest.threads.map { thread in
            var detail: [String] = []
            // 0 is what Mastisk stores for a page written from other pages rather than from a
            // source of its own: not "no evidence", so it is not shown.
            if let sources = thread.sources, sources > 0 { detail.append(sources == 1 ? "1 source" : "\(sources) sources") }
            if !thread.links.isEmpty { detail.append("Related: " + thread.links[0]) }
            return DigestThreadRow(id: thread.articleID, title: thread.title, preview: clipped(thread.body ?? "", 110), detail: detail.joined(separator: " · "))
        }
    }

    /// The line under the date. The server's own summary restates the figures shown as
    /// tiles, so this keeps what they do not say: how many pages were picked from how many.
    /// A quiet day keeps the server's "No agent activity" line.
    public static func digestIntro(_ digest: HubDigest) -> String? {
        if let considered = digest.meta?.considered, let selected = digest.meta?.selected, considered > 0, selected > 0 {
            return "\(selected) of \(considered) updated pages picked for this digest."
        }
        let text = digest.summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty || digest.counters.contains(where: { $0.value > 0 }) ? nil : text
    }

    /// Over the thread list: what it is a selection of.
    public static func digestThreadsHeader(_ digest: HubDigest) -> String {
        guard let considered = digest.meta?.considered, let selected = digest.meta?.selected, considered > 0, selected > 0 else { return "Threads" }
        return "Threads, \(selected) of \(considered) updated pages"
    }

    /// The figures about the day. Mastisk's "Open questions" is a total over the whole
    /// wiki, not part of this digest, so it is not among them; "New concepts" is a
    /// seven-day count, and says so.
    public static func digestFigures(_ digest: HubDigest) -> [HubDigest.Counter] {
        digest.counters.compactMap { counter in
            switch counter.label {
            case "Open questions": nil
            case "New concepts": HubDigest.Counter(label: "New concepts, 7 days", value: counter.value)
            default: counter
            }
        }
    }

    /// Case- and accent-insensitive match on title and summary. Used on the cached list, so
    /// searching works offline; the server's own search covers everything while online.
    public static func filter(_ articles: [HubArticleSummary], query: String) -> [HubArticleSummary] {
        let terms = fold(query).split(whereSeparator: \.isWhitespace)
        guard !terms.isEmpty else { return articles }
        return articles.filter { article in
            let haystack = fold([article.title, article.summary ?? "", article.kind].joined(separator: " "))
            return terms.allSatisfy { haystack.contains($0) }
        }
    }

    public static func subtitle(of article: HubArticleSummary) -> String {
        var parts = [article.kind]
        if let minutes = article.readingMinutes, minutes > 0 { parts.append("\(minutes) min") }
        return parts.joined(separator: " · ")
    }

    /// First non-empty line of a note, clipped. The list answer carries no body, so a note
    /// Mastisk has not summarised yet is named after its file slug ("093000-buy-milk" is
    /// shown as "Buy milk"), not by the raw slug.
    public static func title(of row: HubNoteRow) -> String {
        var text = row.text
        if let note = row.note, (note.summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            text = humanized(slug: note.slug ?? "")
        }
        let line = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        return line.isEmpty ? "Untitled note" : clipped(line, 140)
    }

    /// Drops the "HHMMSS-" time prefix Mastisk puts on inbox files, turns dashes and
    /// underscores into spaces and capitalises the first letter. A slug that is only a
    /// time gives "".
    static func humanized(slug: String) -> String {
        var rest = Substring(slug)
        let digits = rest.prefix { $0.isASCII && $0.isNumber }
        if digits.count == 6, rest.count == 6 || rest.dropFirst(6).first == "-" { rest = rest.dropFirst(7) }
        let words = rest.map { $0 == "-" || $0 == "_" ? " " : $0 }
        let text = String(words).split(separator: " ").joined(separator: " ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    /// What to say under a list with nothing from Mastisk in it. Whether the list has been
    /// downloaded matters: "none yet" on an empty server and "never downloaded" while
    /// offline are different facts, and changes queued on the phone are neither. nil when
    /// the list has rows from Mastisk.
    public static func emptyListText(noun: String, downloaded: Int, hasFetched: Bool, hint: String) -> String? {
        guard downloaded == 0 else { return nil }
        return hasFetched ? "No \(noun) yet. \(hint)" : "No \(noun) have been downloaded from Mastisk yet."
    }

    /// Notes made here and not yet sent, then what Mastisk has.
    public static func noteGroups(_ rows: [HubNoteRow]) -> (queued: [HubNoteRow], downloaded: [HubNoteRow]) {
        (rows.filter(\.isPending), rows.filter { !$0.isPending })
    }

    public static func subtitle(of row: HubNoteRow, now: Date) -> String {
        if row.isPending { return "Waiting to send" }
        var parts: [String] = []
        if let created = row.note?.createdDate { parts.append(HubAge.text(since: created, now: now)) }
        if let classification = row.note?.classification, !classification.isEmpty { parts.append(classification) }
        return parts.joined(separator: " · ")
    }

    fileprivate static func clipped(_ text: String, _ limit: Int) -> String {
        let flat = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard flat.count > limit else { return flat }
        var cut = String(flat.prefix(limit))
        // Never end mid-word: back up to the last space unless the cut already fell on one.
        if flat[flat.index(flat.startIndex, offsetBy: limit)] != " ", let space = cut.lastIndex(of: " ") { cut = String(cut[..<space]) }
        return cut.trimmingCharacters(in: .whitespaces) + "…"
    }

    fileprivate static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}

/// Open tasks first (overdue, then by due date, then priority), done ones after.
public struct TaskSections: Sendable, Equatable {
    /// Changes made on this phone that Mastisk has not confirmed, in their own group so a
    /// task that is only here is never mistaken for one missing from Mastisk.
    public var queued: [HubTaskRow]
    public var open: [HubTaskRow]
    public var done: [HubTaskRow]
    /// What Mastisk itself sent: false while only queued tasks exist.
    public var hasDownloaded: Bool

    /// `today` is the person's own calendar day, `YYYY-MM-DD`: due dates are plain days,
    /// not moments, so they compare as text.
    public init(_ rows: [HubTaskRow], today: String) {
        func rank(_ priority: String?) -> Int {
            switch priority?.lowercased() { case "high": 0; case "medium": 1; case "low": 2; default: 3 }
        }
        func before(_ l: HubTaskRow, _ r: HubTaskRow) -> Bool {
            let ld = l.task.due ?? "9999-99-99", rd = r.task.due ?? "9999-99-99"
            if ld != rd { return ld < rd }
            let lp = rank(l.task.priority), rp = rank(r.task.priority)
            if lp != rp { return lp < rp }
            return l.task.text.localizedStandardCompare(r.task.text) == .orderedAscending
        }
        queued = rows.filter(\.isPending).sorted(by: before)
        let settled = rows.filter { !$0.isPending }
        open = settled.filter { !$0.task.checked }.sorted(by: before)
        done = settled.filter { $0.task.checked }.sorted(by: before)
        hasDownloaded = !settled.isEmpty
    }

    /// A task made offline has no uid on the server yet; it cannot be checked until sent.
    public static func canToggle(_ row: HubTaskRow) -> Bool { !row.task.uid.hasPrefix("pending-") }

    public static func isOverdue(_ task: HubTask, today: String) -> Bool {
        guard !task.checked, let due = task.due else { return false }
        return due < today
    }

    public static func detail(of row: HubTaskRow, today: String) -> String {
        var parts: [String] = []
        if let due = row.task.due {
            parts.append(due == today ? "Due today" : isOverdue(row.task, today: today) ? "Overdue \(due)" : "Due \(due)")
        }
        if let priority = row.task.priority, !priority.isEmpty { parts.append(priority) }
        if let project = row.task.project, !project.isEmpty { parts.append(project) }
        return parts.joined(separator: " · ")
    }

    /// `YYYY-MM-DD` of `date` in the person's calendar.
    public static func day(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

// MARK: Sync screen

public struct SyncRow: Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var detail: String
    /// Refused by Mastisk: the person decides (retry or discard). Pending rows only wait.
    public var isFailed: Bool
}

public enum SyncRows {
    public static func rows(pending: [HubOperation], failed: [HubFailedOperation], now: Date) -> [SyncRow] {
        let refused = failed.map { f in
            SyncRow(id: f.id, title: describe(f.operation.kind), detail: "Mastisk answered \(f.status): \(f.message)", isFailed: true)
        }
        let waiting = pending.map { op in
            var detail = "Queued \(HubAge.text(since: op.createdAt, now: now))"
            if op.attempts > 0 {
                detail += op.attempts == 1 ? ", tried once" : ", tried \(op.attempts) times"
                if let error = op.lastError, !error.isEmpty { detail += ": \(error)" }
            }
            return SyncRow(id: op.id, title: describe(op.kind), detail: detail, isFailed: false)
        }
        return refused + waiting
    }

    public static func describe(_ kind: HubOperation.Kind) -> String {
        switch kind {
        case .createNote(let text): "New note: \(clip(text))"
        case .quickCapture(let text, _): "Capture: \(clip(text))"
        case .createTask(let draft): "New task: \(clip(draft.text))"
        case .setTaskChecked(_, let checked): checked ? "Check off a task" : "Reopen a task"
        case .patchTask: "Edit a task"
        case .deleteNote: "Delete a note"
        case .pinArticle(_, let pinned): pinned ? "Pin an article" : "Unpin an article"
        }
    }

    private static func clip(_ text: String) -> String {
        HubRows.clipped(text, 60)
    }
}

// MARK: Capture and ask

public enum CaptureMode: String, Sendable, CaseIterable, Identifiable {
    /// Stored as a note for Mastisk to classify.
    case note
    /// Mastisk decides what it is: a task, a journal line, a note.
    case quick
    public var id: String { rawValue }
    public var title: String { self == .note ? "Note" : "Quick capture" }
}

public enum CaptureText {
    /// nil when there is nothing to send.
    public static func cleaned(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// What to tell the person about a write, and whether it is a problem.
    public static func message(for outcome: HubWriteOutcome) -> (text: String, isProblem: Bool) {
        switch outcome {
        case .done: ("Saved to Mastisk.", false)
        case .queued: ("Saved on this phone. It will go to Mastisk when it can be reached.", false)
        case .rejected(_, let message): ("Mastisk refused it: \(message)", true)
        }
    }
}

/// One source an answer cites: what to call it and where it leads.
public struct AskSource: Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    /// "Article", "Book note", "Web"...
    public var kind: String
    /// nil: the source has nothing to open.
    public var target: LinkTarget?
    /// The number in the answer's `[S7]` marker. Several sources can come from one book, so
    /// this, not `id`, tells them apart.
    public var number: Int?

    public init(id: String, title: String, kind: String, target: LinkTarget?, number: Int? = nil) {
        self.id = id
        self.title = title
        self.kind = kind
        self.target = target
        self.number = number
    }

    init?(_ source: HubAnswer.Source) {
        guard let title = source.title, !title.isEmpty else { return nil }
        let kind = source.kind ?? ""
        id = source.id ?? title
        number = source.ref.flatMap { $0.hasPrefix("S") ? Int($0.dropFirst()) : nil }
        self.title = title
        self.kind = Self.label(kind)
        // An article is opened by its id; the href decides for everything else.
        if kind == "article", let id = source.id, !id.isEmpty {
            target = .article(id)
        } else {
            target = source.href.flatMap(LinkTarget.parse)
        }
    }

    static func label(_ kind: String) -> String {
        switch kind {
        case "": "Source"
        case "article": "Article"
        case "coreader": "Book note"
        case "web", "web_page": "Web"
        case "journal": "Journal"
        default: kind.prefix(1).uppercased() + kind.dropFirst().replacingOccurrences(of: "_", with: " ")
        }
    }
}

extension HubAnswer {
    /// The sources worth showing, once each.
    public var citedSources: [AskSource] {
        var cited: [AskSource] = []
        for source in sources.compactMap(AskSource.init)
        where !cited.contains(where: { $0.number == source.number && $0.id == source.id }) {
            cited.append(source)
        }
        return cited
    }
}

/// The conversation on the Ask screen. Questions need the server, so nothing here is
/// queued: a failed question stays visible with its reason and can be asked again.
public struct AskTranscript: Sendable, Equatable {
    public struct Turn: Sendable, Equatable, Identifiable {
        public enum Result: Sendable, Equatable {
            case waiting
            case answer(String, sources: [AskSource])
            case failed(String)
        }
        public var id: Int
        public var question: String
        public var result: Result
    }

    public private(set) var turns: [Turn] = []
    /// Passed back to the server so a follow-up continues the same conversation.
    public private(set) var conversationID: String?
    private var nextID = 0

    public init() {}

    public var isWaiting: Bool { turns.contains { $0.result == .waiting } }

    /// Adds the question and returns its turn id. nil for a blank question.
    public mutating func ask(_ question: String) -> Int? {
        guard let text = CaptureText.cleaned(question), !isWaiting else { return nil }
        nextID += 1
        turns.append(Turn(id: nextID, question: text, result: .waiting))
        return nextID
    }

    public mutating func answer(_ turn: Int, with answer: HubAnswer) {
        set(turn, .answer(answer.answer, sources: answer.citedSources))
        if let id = answer.conversationID { conversationID = id }
    }

    /// Replaces the conversation with one the server holds, turn by turn as it was.
    public mutating func load(_ conversation: HubConversation) {
        reset()
        var question: String?
        for message in conversation.messages {
            if message.role == "user" {
                question = message.content
            } else if let asked = question {
                nextID += 1
                let sources = message.response?.citedSources ?? []
                turns.append(Turn(id: nextID, question: asked, result: .answer(message.content, sources: sources)))
                question = nil
            }
        }
        conversationID = conversation.id
    }

    public mutating func fail(_ turn: Int, _ message: String) {
        set(turn, .failed(message))
    }

    public mutating func reset() {
        turns = []
        conversationID = nil
    }

    private mutating func set(_ id: Int, _ result: Turn.Result) {
        if let index = turns.firstIndex(where: { $0.id == id }) { turns[index].result = result }
    }
}
