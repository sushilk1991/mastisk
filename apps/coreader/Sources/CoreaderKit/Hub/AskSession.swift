import Foundation
import Observation

/// Ask on either device: the conversation on screen, kept on the server so the other device
/// finds it. The first time the screen shows it opens the newest conversation, a question
/// continues it, and a new one starts when the person says so.
@MainActor
@Observable
public final class AskSession {
    public private(set) var transcript = AskTranscript()
    /// Newest first: what the person can switch to.
    public private(set) var recent: [HubConversationSummary] = []
    /// Why the last switch did not happen.
    public private(set) var notice: String?

    @ObservationIgnored private let api: MastiskAPI
    @ObservationIgnored private var didOpenLatest = false

    public init(api: MastiskAPI) { self.api = api }

    /// Called whenever the Ask screen appears. Refreshes the list, and the first time that
    /// reaches the server opens the newest conversation, unless the person has already
    /// asked or started a new one.
    public func start() async {
        guard await refreshRecent() else { return }
        guard !didOpenLatest else { return }
        didOpenLatest = true
        guard transcript.turns.isEmpty, let latest = recent.first else { return }
        await open(latest.id)
    }

    public func open(_ id: String) async {
        guard !transcript.isWaiting else { return }
        do {
            let conversation = try await api.askConversation(id: id)
            // The person may have asked while it loaded.
            guard !transcript.isWaiting else { return }
            transcript.load(conversation)
            notice = nil
        } catch {
            notice = HubErrorText.message(for: error)
        }
    }

    public func startNew() {
        guard !transcript.isWaiting else { return }
        didOpenLatest = true
        transcript.reset()
        notice = nil
    }

    public func ask(_ question: String) async {
        guard let turn = transcript.ask(question), let asked = transcript.turns.last?.question else { return }
        do {
            let answer = try await api.ask(asked, conversationID: transcript.conversationID)
            transcript.answer(turn, with: answer)
            _ = await refreshRecent()
        } catch {
            transcript.fail(turn, HubErrorText.message(for: error))
        }
    }

    @discardableResult
    private func refreshRecent() async -> Bool {
        guard let found = try? await api.askConversations(limit: 30) else { return false }
        recent = found.filter { $0.mode == nil || $0.mode == "wiki" }
        return true
    }
}
