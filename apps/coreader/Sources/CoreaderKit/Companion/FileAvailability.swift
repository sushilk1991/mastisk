import Foundation

/// Whether a file's contents are on the phone. iCloud Drive keeps big files in the cloud
/// until they are asked for; opening one that is not here fails, so the app asks first and
/// shows the wait instead of failing quietly.
public enum FileAvailability: Sendable, Equatable {
    case local
    /// iCloud is fetching it now.
    case downloading
    /// In iCloud, not requested yet.
    case notDownloaded
    /// Neither the file nor a placeholder for it is there.
    case missing
}

public enum CloudFiles {
    public static func availability(of url: URL) -> FileAvailability {
        let fm = FileManager.default
        let placeholder = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).icloud")
        // A fresh URL: resource values are cached per URL object.
        let fresh = URL(fileURLWithPath: url.path)
        let values = try? fresh.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey, .ubiquitousItemIsDownloadingKey])
        return classify(
            exists: fm.fileExists(atPath: url.path),
            placeholderExists: fm.fileExists(atPath: placeholder.path),
            isUbiquitous: values?.isUbiquitousItem ?? false,
            status: values?.ubiquitousItemDownloadingStatus,
            isDownloading: values?.ubiquitousItemIsDownloading ?? false)
    }

    /// The rule behind `availability(of:)`, separate so it can be tested without iCloud.
    static func classify(exists: Bool, placeholderExists: Bool, isUbiquitous: Bool,
                         status: URLUbiquitousItemDownloadingStatus?, isDownloading: Bool) -> FileAvailability {
        if !exists { return placeholderExists ? (isDownloading ? .downloading : .notDownloaded) : .missing }
        guard isUbiquitous, let status, status == .notDownloaded else { return .local }
        return isDownloading ? .downloading : .notDownloaded
    }

    /// Asks iCloud for the file. False when it could not be asked (not an iCloud file).
    @discardableResult
    public static func requestDownload(of url: URL) -> Bool {
        (try? FileManager.default.startDownloadingUbiquitousItem(at: url)) != nil
    }

    /// Asks for the file and waits until it arrives, or `timeout` passes. Returns whether
    /// it is local. `onChange` hears each change of state so a screen can show it.
    public static func ensureLocal(_ url: URL, timeout: Duration = .seconds(120),
                                   onChange: @Sendable (FileAvailability) -> Void = { _ in }) async -> Bool {
        var state = availability(of: url)
        onChange(state)
        if state == .local { return true }
        if state == .missing { return false }
        requestDownload(of: url)
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(500))
            let now = availability(of: url)
            if now != state { state = now; onChange(now) }
            if now == .local { return true }
        }
        return false
    }
}
