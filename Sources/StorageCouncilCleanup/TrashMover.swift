import Foundation

public protocol TrashMover: Sendable {
    /// Moves the item to the Trash and returns its new location, or `nil` when
    /// the system does not report one. Implementations must throw, and leave
    /// the item in place, when they cannot move it.
    func moveToTrash(_ url: URL) throws -> URL?
}

/// The volume holding the item has no Trash.
public struct TrashUnavailableError: Error, Equatable {
    public init() {}
}

public struct FileManagerTrashMover: TrashMover {
    public init() {}

    public func moveToTrash(_ url: URL) throws -> URL? {
        var trashed: NSURL?
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: &trashed)
        } catch CocoaError.featureUnsupported {
            throw TrashUnavailableError()
        }
        return trashed as URL?
    }
}
