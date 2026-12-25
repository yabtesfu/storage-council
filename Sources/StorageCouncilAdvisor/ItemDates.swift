import Foundation

public struct ItemDates: Equatable, Sendable {
    public var modified: Date?
    public var created: Date?

    public init(modified: Date? = nil, created: Date? = nil) {
        self.modified = modified
        self.created = created
    }
}

/// Where the dates of an item come from when the scan did not record them.
public protocol ItemDateSource: Sendable {
    func dates(atPath path: String) -> ItemDates
}

/// No dates. Used where a request must not depend on the file system.
public struct NoDates: ItemDateSource {
    public init() {}
    public func dates(atPath path: String) -> ItemDates { ItemDates() }
}

/// Reads the modification and creation dates with `lstat`, so a symbolic link
/// reports its own dates and the file it points to is never touched. Only
/// metadata is read, never contents.
public struct FileSystemDates: ItemDateSource {
    public init() {}

    public func dates(atPath path: String) -> ItemDates {
        // A trailing slash makes lstat follow a link, and a NUL would end the path early.
        var trimmed = Substring(path)
        while trimmed.count > 1, trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard !trimmed.unicodeScalars.contains("\u{0}") else { return ItemDates() }
        var info = stat()
        guard lstat(String(trimmed), &info) == 0 else { return ItemDates() }
        return ItemDates(modified: Self.date(info.st_mtimespec), created: Self.date(info.st_birthtimespec))
    }

    /// A zero or negative stamp means the volume does not record the value.
    private static func date(_ stamp: timespec) -> Date? {
        guard stamp.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(stamp.tv_sec) + TimeInterval(stamp.tv_nsec) / 1_000_000_000)
    }
}
