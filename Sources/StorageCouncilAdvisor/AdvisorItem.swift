import Foundation

public enum ItemKind: String, Codable, Sendable {
    case file
    case folder
}

/// An item the scan found, as the advisor sees it. The advisor has its own
/// input type so it does not depend on Core; the app converts into it.
public struct AdvisorItem: Hashable, Sendable {
    /// Absolute path as the scan reported it.
    public var path: String
    public var kind: ItemKind
    /// Allocated size in bytes.
    public var sizeBytes: Int64
    public var modified: Date?
    public var created: Date?
    /// Used by local rules only. It is never part of a request.
    public var categoryName: String

    public init(
        path: String,
        kind: ItemKind,
        sizeBytes: Int64,
        modified: Date? = nil,
        created: Date? = nil,
        categoryName: String
    ) {
        self.path = path
        self.kind = kind
        self.sizeBytes = sizeBytes
        self.modified = modified
        self.created = created
        self.categoryName = categoryName
    }
}
