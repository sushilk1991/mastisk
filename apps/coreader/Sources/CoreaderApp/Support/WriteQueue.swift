import CoreaderKit
import Foundation

/// Runs file writes one at a time per key, in the order they were asked for.
///
/// Notes and book metadata are whole-file rewrites. Two of them racing would each read
/// the same old file and one would win, silently dropping the other's change; and a
/// write still queued when the app quits would be lost. Everything that writes
/// `notes.md` or `book.json` goes through here, and quitting waits for `drain()`.
///
/// With a Mastisk mirror in use, `writer` is the one `RemoteLibrarySync` applies its
/// downloads and merges through, and every write here runs inside it: the app's writes
/// and the sync's take turns instead of racing on the same file.
@MainActor
final class WriteQueue {
    static let shared = WriteQueue()

    private var tails: [String: Task<Void, Never>] = [:]
    private var pending = 0

    /// The mirror's writer, or nil for a plain folder.
    var writer: LibraryWriter?
    /// Called after each write that finished, failed or not: the mirror sends it soon.
    var onWriteFinished: (@MainActor () -> Void)?

    private func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        if let writer { return try await writer.perform { _ in try work() } }
        return try await offMain(work)
    }

    /// Queues `work` behind earlier work for the same key.
    func enqueue(_ key: String, _ work: @escaping @Sendable () throws -> Void, onError: (@MainActor (Error) -> Void)? = nil) {
        let previous = tails[key]
        pending += 1
        tails[key] = Task {
            await previous?.value
            do { try await run(work) } catch { onError?(error) }
            pending -= 1
            onWriteFinished?()
        }
    }

    /// Queues `work` and returns its result once its turn has come and gone.
    func perform<T: Sendable>(_ key: String, _ work: @escaping @Sendable () throws -> T) async throws -> T {
        let previous = tails[key]
        pending += 1
        let task = Task { () throws -> T in
            await previous?.value
            defer { pending -= 1; onWriteFinished?() }
            return try await run(work)
        }
        tails[key] = Task { _ = try? await task.value }
        return try await task.value
    }

    /// Waits for queued writes, but not forever: a write stuck on a file iCloud will not
    /// hand over must not keep the app from quitting. Returns whether everything finished.
    @discardableResult
    func drain(within limit: Duration) async -> Bool {
        let deadline = ContinuousClock.now + limit
        while pending > 0, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(40))
        }
        return pending == 0
    }

    var hasPendingWrites: Bool { pending > 0 }

    /// Returns when every queued write has finished.
    func drain() async {
        while pending > 0 {
            for task in Array(tails.values) { await task.value }
        }
    }

    static func notes(_ bookID: String) -> String { "notes:" + bookID }
    static func book(_ bookID: String) -> String { "book:" + bookID }
}
