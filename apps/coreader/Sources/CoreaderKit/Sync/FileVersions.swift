import Foundation

/// One unresolved conflict version of a file: what iCloud kept when two devices changed
/// the file apart.
public struct ConflictVersion: Sendable, Hashable {
    /// Where the version's bytes can be read.
    public var url: URL
    public var modified: Date?
    /// The device that saved it, when known.
    public var deviceName: String?
    /// False while iCloud has the version's bytes but not on this device yet. Reading it
    /// then yields nothing or a stub, and removing it would delete the only copy.
    public var hasLocalContents: Bool

    public init(url: URL, modified: Date? = nil, deviceName: String? = nil, hasLocalContents: Bool = true) {
        self.url = url
        self.modified = modified
        self.deviceName = deviceName
        self.hasLocalContents = hasLocalContents
    }
}

/// The part of `NSFileVersion` that conflict resolution needs, behind a protocol because
/// real iCloud conflicts cannot be produced in a unit test: tests use a fake.
public protocol FileVersionProviding: Sendable {
    /// Unresolved conflict versions of `file`, not including the file itself.
    func unresolvedConflicts(of file: URL) -> [ConflictVersion]
    /// Marks the versions resolved and removes them. Only called after the merged file
    /// has been written.
    func markResolvedAndRemove(_ versions: [ConflictVersion], of file: URL) throws
}

/// `NSFileVersion`, as iCloud Drive exposes conflicts. Not exercised by the unit tests.
public struct SystemFileVersions: FileVersionProviding {
    public init() {}

    public func unresolvedConflicts(of file: URL) -> [ConflictVersion] {
        (NSFileVersion.unresolvedConflictVersionsOfItem(at: file) ?? []).map {
            ConflictVersion(
                url: $0.url, modified: $0.modificationDate, deviceName: $0.localizedNameOfSavingComputer,
                hasLocalContents: $0.hasLocalContents)
        }
    }

    public func markResolvedAndRemove(_ versions: [ConflictVersion], of file: URL) throws {
        let live = NSFileVersion.unresolvedConflictVersionsOfItem(at: file) ?? []
        for version in versions {
            // Gone already (another process resolved it): nothing left to do for it.
            guard let match = live.first(where: { $0.url == version.url }) else { continue }
            match.isResolved = true
            try match.remove()
        }
    }
}
