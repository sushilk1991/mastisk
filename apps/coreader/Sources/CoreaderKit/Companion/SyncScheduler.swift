import Foundation

/// When the library sync runs besides launch and foreground: a few seconds after the last
/// local write (so a burst of highlights is one sync), and on a timer while the app is open.
public actor SyncScheduler {
    private let debounce: Duration
    private let interval: Duration
    private let run: @Sendable () async -> Void
    /// Each `touch` bumps it; a waiting touch fires only if no later one came.
    private var generation = 0
    private var ticker: Task<Void, Never>?

    public init(debounce: Duration = .seconds(2), interval: Duration = .seconds(30), run: @escaping @Sendable () async -> Void) {
        self.debounce = debounce
        self.interval = interval
        self.run = run
    }

    /// A local write happened: run once `debounce` after the last call. A run that is
    /// already going is never cancelled by a later touch; the touch just schedules another.
    public func touch() {
        generation += 1
        let mine = generation
        Task { [debounce] in
            try? await Task.sleep(for: debounce)
            await self.fire(ifStill: mine)
        }
    }

    /// True while the app is in the foreground: runs every `interval`, starting one
    /// interval from now (the caller syncs at the moment it becomes active).
    public func setActive(_ active: Bool) {
        ticker?.cancel()
        ticker = nil
        guard active else { return }
        ticker = Task { [interval, run] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                if Task.isCancelled { break }
                await run()
            }
        }
    }

    private func fire(ifStill mine: Int) async {
        guard mine == generation else { return }
        await run()
    }
}
