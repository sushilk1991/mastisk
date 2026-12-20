import Foundation
import Observation

/// Ask on either device: the thread on screen, kept on the server so the other device
/// finds it. The first time the Mac's screen shows it opens the newest conversation, a
/// question continues it, and a new one starts when the person says so. The phone shows
/// the list first (`conversations`) and opens threads from it or from an "Ask about this"
/// button (`open(scope:selection:)`).
@MainActor
@Observable
public final class AskSession {
    public private(set) var transcript = AskTranscript()
    /// Newest first: every conversation the server lists.
    public private(set) var conversations: [HubConversationSummary] = []
    /// Newest first, without live-web ones: what the Mac's picker offers.
    public private(set) var recent: [HubConversationSummary] = []
    /// What the open thread is about. Cleared by the person, it is dropped for the
    /// following questions (the server drops it from the conversation too).
    public private(set) var scope: HubAskScope?
    /// A passage to ask about; it goes with the next question only.
    public private(set) var selection: String?
    /// Adds live web evidence to the next questions.
    public var research = false
    /// An "Ask about this" found a thread about the same thing and showed it, so the screen
    /// can offer a new one beside it.
    public private(set) var reopenedEarlier = false
    /// True from the first request until the list has been fetched once.
    public private(set) var isLoadingList = true
    /// A conversation is being fetched to open.
    public private(set) var isOpening = false
    /// Why the last switch did not happen.
    public private(set) var notice: String?

    @ObservationIgnored private let api: MastiskAPI
    @ObservationIgnored private var didOpenLatest = false

    public init(api: MastiskAPI) { self.api = api }

    /// Called whenever the Mac's Ask screen appears. Refreshes the list, and the first time
    /// that reaches the server opens the newest conversation, unless the person has already
    /// asked or started a new one.
    public func start() async {
        guard await refresh() else { return }
        guard !didOpenLatest else { return }
        didOpenLatest = true
        guard transcript.turns.isEmpty, let latest = recent.first else { return }
        await open(latest.id)
    }

    @discardableResult
    public func refresh() async -> Bool {
        defer { isLoadingList = false }
        guard let found = try? await api.askConversations(limit: 100) else { return false }
        conversations = found
        recent = found.filter { $0.mode == nil || $0.mode == "wiki" }
        return true
    }

    public func open(_ id: String) async {
        guard !transcript.isWaiting else { return }
        isOpening = true
        defer { isOpening = false }
        do {
            let conversation = try await api.askConversation(id: id)
            // The person may have asked while it loaded.
            guard !transcript.isWaiting else { return }
            transcript.load(conversation)
            scope = conversation.scope
            research = conversation.mode == "research"
            selection = nil
            reopenedEarlier = false
            notice = nil
        } catch {
            notice = HubErrorText.message(for: error)
        }
    }

    /// "Ask about this": the newest thread about the same scope when there is one (and the
    /// screen then offers a new one), else an empty thread with the scope on it. A
    /// `selection` is carried either way and goes with the next question.
    public func open(scope: HubAskScope?, selection: String? = nil) async {
        guard !transcript.isWaiting else { return }
        startNew(scope: scope, selection: selection)
        guard let scope else { return }
        if conversations.isEmpty { await refresh() }
        guard self.scope == scope, transcript.turns.isEmpty,
              let earlier = conversations.first(where: { $0.scope == scope }) else { return }
        await open(earlier.id)
        guard transcript.conversationID == earlier.id else { return }
        self.selection = selection.flatMap(Self.cleanedSelection)
        reopenedEarlier = true
    }

    /// An empty thread, about `scope` when given.
    public func startNew(scope: HubAskScope? = nil, selection: String? = nil) {
        guard !transcript.isWaiting else { return }
        didOpenLatest = true
        transcript.reset()
        self.scope = scope
        self.selection = selection.flatMap(Self.cleanedSelection)
        research = false
        reopenedEarlier = false
        notice = nil
    }

    public func clearScope() { scope = nil }
    public func clearSelection() { selection = nil }

    public func ask(_ question: String) async {
        guard let turn = transcript.ask(question), let asked = transcript.turns.last?.question else { return }
        let sentSelection = selection
        selection = nil
        reopenedEarlier = false
        do {
            let answer = try await api.ask(asked, conversationID: transcript.conversationID, scope: scope,
                                           selection: sentSelection, research: research)
            transcript.answer(turn, with: answer)
            _ = await refresh()
        } catch {
            selection = sentSelection ?? selection
            transcript.fail(turn, HubErrorText.message(for: error))
        }
    }

    /// Removes a conversation from the server. The open one is emptied.
    public func delete(_ id: String) async {
        let before = conversations
        conversations.removeAll { $0.id == id }
        recent.removeAll { $0.id == id }
        do {
            try await api.deleteAskConversation(id: id)
            if transcript.conversationID == id, !transcript.isWaiting { startNew() }
            notice = nil
        } catch {
            conversations = before
            recent = before.filter { $0.mode == nil || $0.mode == "wiki" }
            notice = HubErrorText.message(for: error)
        }
    }

    /// The server takes up to 6000 characters of selection; a longer passage is cut at a
    /// word rather than refused.
    static func cleanedSelection(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(6_000))
    }
}
