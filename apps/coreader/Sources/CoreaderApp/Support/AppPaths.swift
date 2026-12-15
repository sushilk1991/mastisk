import CoreaderKit
import Foundation

/// Where this run keeps what is not the library: its own user data (the hub's outbox,
/// conflict backups) and its preferences.
///
/// Normally the usual places. With `COREADER_SUPPORT` (set by `scripts/dev_start.sh`
/// beside `COREADER_LIBRARY` and `COREADER_CACHES`) all of it moves into a scratch folder,
/// and the code that would reach outside this app (the `mastisk` command, Tailscale, the
/// remembered Mastisk address, `~/.local/bin`) stands down, so a development instance
/// cannot touch the installed app's state or the machine's real Mastisk.
enum AppPaths {
    static let isolatedSupport: URL? = ProcessInfo.processInfo.environment["COREADER_SUPPORT"]
        .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }

    static var isIsolated: Bool { isolatedSupport != nil }

    /// `~/Library/Application Support/Coreader`: data that cannot be rebuilt, unlike `caches`.
    static var support: URL {
        if let isolatedSupport { return isolatedSupport }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("Coreader", isDirectory: true)
    }

    /// `~/Library/Caches/Coreader`, or `COREADER_CACHES`.
    static var caches: URL { LibraryConfig.cachesRoot }

    /// Preferences. An isolated run reads and writes `<support>/defaults.plist` and nothing
    /// else, not even the installed app's domain.
    /// `UserDefaults` is documented thread-safe; the compiler just cannot see that.
    nonisolated(unsafe) static let defaults: UserDefaults = {
        guard let isolatedSupport else { return .standard }
        try? FileManager.default.createDirectory(at: isolatedSupport, withIntermediateDirectories: true)
        // Falling back to the shared domain would quietly end the isolation, so stop instead.
        guard let suite = UserDefaults(suiteName: isolatedSupport.appendingPathComponent("defaults").path) else {
            fatalError("COREADER_SUPPORT is set but its preferences file cannot be opened")
        }
        return suite
    }()
}
