import Foundation

/// Why an item was not planned or not moved.
public enum CleanupRefusal: Error, Equatable, Sendable {
    case invalidPath
    case missing
    case unreadable
    case symbolicLink
    /// Neither a file nor a folder, such as a socket.
    case unsupportedType
    case protectedLocation
    case containsProtectedLocation
    case volumeRoot
    case tooShallow
    case notEligible
    case containsVolume
    /// A parent folder now leads somewhere else.
    case pathRedirected
    case changed
}

/// An item as it was when planned.
public struct CleanupItem: Sendable, Equatable {
    public let url: URL
    public let isFolder: Bool
    /// Bytes allocated on disk, counting a file with several hard links once.
    public let allocatedSize: Int64

    let path: ResolvedPath
    let fingerprint: Fingerprint
    let contents: [String: Fingerprint]

    /// The item's bytes that are not already in `counted`, which gains them.
    func allocatedSize(skipping counted: inout Set<FileIdentity>) -> Int64 {
        Self.allocatedSize(fingerprint, contents, skipping: &counted)
    }

    static func allocatedSize(
        _ fingerprint: Fingerprint,
        _ contents: [String: Fingerprint],
        skipping counted: inout Set<FileIdentity>
    ) -> Int64 {
        ([fingerprint] + contents.values).reduce(0) { total, entry in
            counted.insert(entry.identity).inserted ? total + entry.allocatedSize : total
        }
    }
}

public struct CleanupPlan: Sendable, Equatable {
    public struct Refused: Sendable, Equatable {
        public let url: URL
        public let reason: CleanupRefusal
    }

    public let items: [CleanupItem]
    public let refused: [Refused]

    /// The chosen items with their original records. Use this when the user
    /// confirms only part of a plan: planning again would record changes made
    /// since the items were shown.
    public func keeping(_ isIncluded: (CleanupItem) -> Bool) -> CleanupPlan {
        CleanupPlan(items: items.filter(isIncluded), refused: refused)
    }
}

public enum CleanupFailure: Equatable, Sendable {
    case refused(CleanupRefusal)
    case trashUnavailable
    case moveFailed(String)
}

public struct CleanupReport: Sendable, Equatable {
    public enum Result: Sendable, Equatable {
        /// The destination is `nil` when the system did not report it.
        case moved(to: URL?)
        case failed(CleanupFailure)
    }

    public struct Outcome: Sendable, Equatable {
        public let item: CleanupItem
        public let result: Result
    }

    /// One entry for each planned item, in plan order.
    public let outcomes: [Outcome]

    /// Allocated bytes of the moved items, counting a file they share through
    /// hard links once.
    public var movedBytes: Int64 {
        var counted: Set<FileIdentity> = []
        return outcomes.reduce(0) { total, outcome in
            guard case .moved = outcome.result else { return total }
            return total + outcome.item.allocatedSize(skipping: &counted)
        }
    }
}

/// Plans and performs moves to the Trash. Both calls read the disk, and folders
/// are read in full, so call them off the main actor.
public struct CleanupEngine: Sendable {
    private let policy: CleanupPolicy
    private let mover: any TrashMover
    /// Lets tests change a folder after its contents have been read again.
    var didReread: @Sendable () -> Void = {}

    public init(policy: CleanupPolicy, mover: any TrashMover) {
        self.policy = policy
        self.mover = mover
    }

    /// Checks each item against the policy and records its current state.
    /// Changes nothing on disk.
    public func plan(_ urls: [URL]) -> CleanupPlan {
        var items: [CleanupItem] = []
        var refused: [CleanupPlan.Refused] = []
        for url in urls {
            do throws(CleanupRefusal) {
                items.append(try inspect(url))
            } catch {
                refused.append(.init(url: url, reason: error))
            }
        }
        return CleanupPlan(items: items, refused: refused)
    }

    /// Moves each planned item that still matches its record. Pass the plan the
    /// user confirmed. Overlapping items fail safely: moving one changes the
    /// record of the other, which is then refused.
    /// A failure does not stop the remaining items.
    ///
    /// The Trash API takes a path, so a change made between the last check and
    /// the move is not detected. For a folder the window includes the time
    /// taken to read its contents.
    public func perform(_ plan: CleanupPlan) -> CleanupReport {
        CleanupReport(outcomes: plan.items.map { .init(item: $0, result: move($0)) })
    }

    private func inspect(_ url: URL) throws(CleanupRefusal) -> CleanupItem {
        let path = try ResolvedPath(url)
        let fingerprint = try Fingerprint(atPath: path.string)
        if fingerprint.type == S_IFLNK { throw .symbolicLink }
        let isFolder = fingerprint.type == S_IFDIR
        guard isFolder || fingerprint.type == S_IFREG else { throw .unsupportedType }
        if let refusal = policy.refusal(for: path) { throw refusal }

        let contents = isFolder
            ? try contentsRecord(ofFolder: path.string, device: fingerprint.identity.device)
            : [:]
        var counted: Set<FileIdentity> = []
        let allocatedSize = CleanupItem.allocatedSize(fingerprint, contents, skipping: &counted)
        return CleanupItem(
            url: URL(filePath: path.string, directoryHint: isFolder ? .isDirectory : .notDirectory),
            isFolder: isFolder,
            allocatedSize: allocatedSize,
            path: path,
            fingerprint: fingerprint,
            contents: contents
        )
    }

    private func revalidate(_ item: CleanupItem) throws(CleanupRefusal) {
        let path = item.path.string
        guard try ResolvedPath(item.url) == item.path else { throw .pathRedirected }
        let current = try Fingerprint(atPath: path)
        if current.type == S_IFLNK { throw .symbolicLink }
        if let refusal = policy.refusal(for: item.path) { throw refusal }
        guard current == item.fingerprint else { throw .changed }
        guard item.isFolder else { return }
        let contents = try contentsRecord(ofFolder: path, device: current.identity.device)
        guard contents == item.contents else { throw .changed }
        didReread()
        // Reading a large folder takes time, so look at the folder once more.
        guard try Fingerprint(atPath: path) == item.fingerprint else { throw .changed }
    }

    private func move(_ item: CleanupItem) -> CleanupReport.Result {
        do throws(CleanupRefusal) {
            try revalidate(item)
        } catch {
            return .failed(.refused(error))
        }
        do {
            return .moved(to: try mover.moveToTrash(item.url))
        } catch is TrashUnavailableError {
            return .failed(.trashUnavailable)
        } catch {
            return .failed(.moveFailed(error.localizedDescription))
        }
    }
}
