import Foundation

/// One write the person made that Mastisk has not confirmed yet.
public struct HubOperation: Sendable, Equatable, Codable, Identifiable {
    public enum Kind: Sendable, Equatable, Codable {
        case createNote(text: String)
        /// A note written in reply to an open question on a page; Mastisk links it to the page.
        case answerQuestion(articleID: String, heading: String, questionHTML: String, text: String)
        /// `ts` is when the person typed it (ISO 8601), so "tomorrow" means their tomorrow.
        case quickCapture(text: String, ts: String)
        case createTask(HubTaskDraft)
        /// Absolute state, not a flip, so resending is harmless.
        case setTaskChecked(uid: String, checked: Bool)
        case patchTask(uid: String, patch: HubTaskPatch)
        case deleteNote(id: Int)
        case pinArticle(id: String, pinned: Bool)
        /// A capture the person filed as a chosen kind and/or with a picked due date; one made
        /// with neither is `quickCapture`.
        case captureAs(text: String, ts: String, kind: HubCaptureKind?, due: String?)
        /// File a triage item as `target`. A raw note filed elsewhere is deleted afterwards, so it
        /// does not stay behind as a duplicate.
        case reclassify(itemID: String, target: HubTriageTarget)
        /// Set (or, with nil, remove) a to-do's reminder. `title` is the to-do's text.
        case setTaskReminder(uid: String, title: String, fireAt: String?)
    }

    /// A UUID; it is also the `Idempotency-Key` of every request this operation makes.
    public var id: String
    public var kind: Kind
    public var createdAt: Date
    /// Flushes that tried this operation and did not finish it.
    public var attempts: Int
    public var lastError: String?

    public init(_ kind: Kind, id: String = UUID().uuidString, createdAt: Date = Date()) {
        self.id = id
        self.kind = kind
        self.createdAt = createdAt
        self.attempts = 0
        self.lastError = nil
    }
}

/// An operation Mastisk refused (a 4xx). It is kept, not dropped, so a person can decide.
public struct HubFailedOperation: Sendable, Equatable, Codable, Identifiable {
    public var operation: HubOperation
    public var status: Int
    public var message: String
    public var failedAt: Date
    public var id: String { operation.id }
}

public struct HubFlushResult: Sendable, Equatable {
    /// Why a flush ended with work still queued.
    public enum Stop: Sendable, Equatable {
        case unreachable(String)
        /// The server answered with trouble of its own (5xx, or throttling): try again later.
        case serverTrouble(status: Int, message: String)
        /// A 2xx that was not Mastisk's own answer: nothing is known to be delivered.
        case badResponse(String)
        case cancelled
        /// The queue could not be written to disk.
        case saveFailed(String)
    }
    public var sent = 0
    public var movedToFailed = 0
    public var remaining = 0
    public var stopped: Stop?
    /// Another flush was already running, so this call did nothing.
    public var wasAlreadyRunning = false
}

/// The writes waiting for Mastisk, kept in one JSON file. This is the person's data, not a
/// cache: the file is replaced atomically, saved after every change, and never discarded
/// when it cannot be read.
///
/// Operations are sent strictly in order. A crash in the middle of a flush leaves the file as
/// it was before the call in flight, so the next flush repeats at most that one operation,
/// with the same idempotency key.
public actor HubOutbox {
    private struct Stored: Codable, Equatable {
        var version = 1
        var pending: [HubOperation] = []
        var failed: [HubFailedOperation] = []
    }

    private let fileURL: URL
    private let now: @Sendable () -> Date
    private var stored: Stored
    private var flushing = false
    /// The operation whose request is in the air; it must not be rewritten under it.
    private var inFlight: String?
    /// What Mastisk answered to captures sent in this run, by operation id, until read.
    private var captureResults: [String: HubCaptureResult] = [:]

    /// Set when the file existed but could not be decoded: where it was moved to. It is
    /// kept for a person to look at; the outbox itself starts empty.
    public nonisolated let unreadableBackup: URL?

    /// Throws when the file exists but cannot be read, or cannot be moved aside: either way
    /// carrying on could overwrite someone's queued writes.
    public init(fileURL: URL, now: @escaping @Sendable () -> Date = { Date() }) throws {
        self.fileURL = fileURL
        self.now = now
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            stored = Stored()
            unreadableBackup = nil
            return
        }
        let data = try Data(contentsOf: fileURL)
        if let decoded = try? LibraryJSON.decoder().decode(Stored.self, from: data), decoded.version == 1 {
            stored = decoded
            unreadableBackup = nil
        } else {
            let stamp = ISODate.string(now()).replacingOccurrences(of: ":", with: "").replacingOccurrences(of: "-", with: "")
            var aside = fileURL.deletingLastPathComponent().appendingPathComponent(fileURL.lastPathComponent + ".unreadable-" + stamp)
            var copy = 1
            while FileManager.default.fileExists(atPath: aside.path) {
                copy += 1
                aside = fileURL.deletingLastPathComponent().appendingPathComponent(fileURL.lastPathComponent + ".unreadable-\(stamp)-\(copy)")
            }
            try FileManager.default.moveItem(at: fileURL, to: aside)
            stored = Stored()
            unreadableBackup = aside
        }
    }

    /// The answer to a capture that has gone out, once; nil when it is still queued, was sent in
    /// an earlier run of the app, or was already read.
    public func takeCaptureResult(id: String) -> HubCaptureResult? { captureResults.removeValue(forKey: id) }

    public var pending: [HubOperation] { stored.pending }
    public var failed: [HubFailedOperation] { stored.failed }

    /// Queues a write. A second `setTaskChecked` for the same task replaces an earlier one
    /// that has not started yet, since only the last state matters. Throws, leaving the queue
    /// as it was, if the file cannot be saved: a write that is not on disk is not queued.
    public func enqueue(_ operation: HubOperation) throws {
        let before = stored
        if case .setTaskChecked(let uid, _) = operation.kind {
            stored.pending.removeAll { other in
                if case .setTaskChecked(let otherUID, _) = other.kind { return otherUID == uid && other.id != inFlight }
                return false
            }
        }
        stored.pending.append(operation)
        try commit(restoring: before)
    }

    /// Puts a failed operation back at the end of the queue, after everything already waiting.
    public func retry(id: String) throws {
        guard let index = stored.failed.firstIndex(where: { $0.id == id }) else { return }
        let before = stored
        stored.pending.append(stored.failed.remove(at: index).operation)
        try commit(restoring: before)
    }

    /// Drops a queued or failed operation. Discarding a queued `createNote` is how a person
    /// takes back a note that never reached Mastisk. (If its request is in the air right now it
    /// may still arrive; the flush then finds it gone and carries on.)
    public func discard(id: String) throws {
        let before = stored
        stored.pending.removeAll { $0.id == id }
        stored.failed.removeAll { $0.id == id }
        guard stored != before else { return }
        try commit(restoring: before)
    }

    /// Sends the queue in order until it is empty or the server cannot be relied on.
    public func flush(using api: MastiskAPI) async -> HubFlushResult {
        var result = HubFlushResult()
        guard !flushing else {
            result.wasAlreadyRunning = true
            result.remaining = stored.pending.count
            return result
        }
        flushing = true
        defer { flushing = false }

        // The queue is re-read on every pass, so writes that arrive during a flush are
        // sent by it too. Nothing suspends between the last empty check and the reset of
        // `flushing`, so none can be left behind.
        while let operation = stored.pending.first {
            inFlight = operation.id
            let outcome = await Self.send(operation, with: api)
            inFlight = nil
            if case .sent(let result?) = outcome { captureResults[operation.id] = result }
            // The person may have discarded it while the request was out.
            guard let index = stored.pending.firstIndex(where: { $0.id == operation.id }) else { continue }
            switch outcome {
            case .sent:
                stored.pending.remove(at: index)
                result.sent += 1
            case .rejected(let status, let message):
                var failed = stored.pending.remove(at: index)
                failed.attempts += 1
                failed.lastError = message
                stored.failed.append(HubFailedOperation(operation: failed, status: status, message: message, failedAt: now()))
                result.movedToFailed += 1
            case .stop(let reason, let message):
                // A cancelled flush says nothing about the operation or the server.
                if reason != .cancelled {
                    stored.pending[index].attempts += 1
                    stored.pending[index].lastError = message
                }
                result.stopped = reason
            }
            do {
                try commit(restoring: nil)
            } catch {
                // What was sent stays sent in memory, so this process does not send it again.
                result.stopped = .saveFailed("\(error)")
            }
            if result.stopped != nil { break }
        }
        result.remaining = stored.pending.count
        return result
    }

    // MARK: Sending

    private enum Outcome {
        case sent(HubCaptureResult? = nil)
        case rejected(status: Int, message: String)
        case stop(HubFlushResult.Stop, message: String)
    }

    private static func send(_ operation: HubOperation, with api: MastiskAPI) async -> Outcome {
        let key = operation.id
        do {
            switch operation.kind {
            case .createNote(let text): try await api.createNote(text: text, source: .pwa, idempotencyKey: key)
            case .answerQuestion(let articleID, let heading, let questionHTML, let text):
                try await api.createNote(text: text, source: .pwa, context: HubNoteContext(articleID: articleID, sectionHeading: heading, questionHTML: questionHTML),
                                         idempotencyKey: key)
            case .quickCapture(let text, let ts):
                return .sent(try await api.quickCapture(text: text, ts: ts, idempotencyKey: key))
            case .captureAs(let text, let ts, let kind, let due):
                return .sent(try await api.quickCapture(text: text, ts: ts, kind: kind, due: due, idempotencyKey: key))
            case .reclassify(let itemID, let target):
                try await api.reclassify(itemID: itemID, to: target, idempotencyKey: key)
                // The raw note is now filed elsewhere; the copy left in Notes would be a duplicate.
                if itemID.hasPrefix("note:"), let id = Int(itemID.dropFirst(5)), target != .note, target != .dismiss {
                    do { try await api.deleteNote(id: id, idempotencyKey: key + ":note") }
                    catch HubError.http(404, _) {}
                }
            case .setTaskReminder(let uid, let title, let fireAt):
                try await api.setTaskReminder(uid: uid, title: title, fireAt: fireAt, idempotencyKey: key)
            case .createTask(let draft): try await api.createTask(draft, idempotencyKey: key)
            case .setTaskChecked(let uid, let checked): try await api.setChecked(uid: uid, checked, idempotencyKey: key)
            case .patchTask(let uid, let patch): try await api.patchTask(uid: uid, patch, idempotencyKey: key)
            case .deleteNote(let id): try await api.deleteNote(id: id, idempotencyKey: key)
            case .pinArticle(let id, let pinned): try await api.setPinned(articleID: id, pinned, idempotencyKey: key)
            }
            return .sent()
        } catch let error as HubError {
            switch error {
            case .unreachable(let why): return .stop(.unreachable(why), message: error.description)
            case .badResponse(let why): return .stop(.badResponse(why), message: error.description)
            case .http(let status, let message):
                // Deleting what is already gone is the outcome that was asked for.
                if status == 404, case .deleteNote = operation.kind { return .sent() }
                // Reclassifying what is already filed (the person did it from another screen).
                if status == 404, case .reclassify = operation.kind { return .sent() }
                // 4xx means this request is wrong, so resending cannot help. 408 and 429 are
                // the exceptions: they say "not now", and 3xx (redirects are never followed)
                // means the address is wrong for everything, not for this one write.
                // A 409 "in progress" is Mastisk still working on an earlier try of this same
                // key (the first request timed out here, not there): the next try gets the
                // stored answer, so it waits. Any other 409 is a refusal.
                let stillRunning = status == 409 && message.localizedCaseInsensitiveContains("in progress")
                let transient = status >= 500 || status < 400 || status == 408 || status == 429 || stillRunning
                return transient ? .stop(.serverTrouble(status: status, message: message), message: error.description)
                                 : .rejected(status: status, message: message)
            }
        } catch is CancellationError {
            return .stop(.cancelled, message: "cancelled")
        } catch {
            return .stop(.unreachable("\(error)"), message: "\(error)")
        }
    }

    // MARK: Disk

    private func commit(restoring previous: Stored?) throws {
        do {
            try AtomicFile.write(try LibraryJSON.encoder().encode(stored), to: fileURL)
        } catch {
            if let previous { stored = previous }
            throw error
        }
    }
}
