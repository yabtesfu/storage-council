import Foundation

/// Which items the engine may move.
///
/// Protection wins over eligibility: a protected item is refused even inside an
/// allowed folder. An item is also refused when it contains a protected
/// location, since moving it would move that location too.
public struct CleanupPolicy: Sendable, Equatable {
    /// Items strictly inside these folders are eligible. The folders themselves
    /// are not. A symbolic link listed here matches nothing.
    public var allowedFolders: [URL]
    /// Refused along with everything inside them.
    public var protectedTrees: [URL]
    /// Refused themselves. Their contents are judged by the other rules.
    public var protectedFolders: [URL]
    /// The fewest path components an eligible item may have.
    public var minimumDepth: Int

    public init(
        allowedFolders: [URL],
        protectedTrees: [URL],
        protectedFolders: [URL],
        minimumDepth: Int
    ) {
        self.allowedFolders = allowedFolders
        self.protectedTrees = protectedTrees
        self.protectedFolders = protectedFolders
        self.minimumDepth = minimumDepth
    }

    /// The policy for the shipping app. No folder is eligible yet, so it refuses
    /// every item. Adding a folder is a product decision for the user.
    public static func production(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> CleanupPolicy {
        let systemTrees = [
            "/System", "/Library", "/private", "/Applications",
            "/usr", "/bin", "/sbin", "/opt", "/cores", "/dev",
        ]
        let homeTrees = ["Library/Mobile Documents", "Library/CloudStorage", ".Trash"]
        return CleanupPolicy(
            allowedFolders: [],
            protectedTrees: systemTrees.map { URL(filePath: $0, directoryHint: .isDirectory) }
                + homeTrees.map { home.appending(path: $0, directoryHint: .isDirectory) },
            protectedFolders: [URL(filePath: "/", directoryHint: .isDirectory),
                               URL(filePath: "/Volumes", directoryHint: .isDirectory),
                               home],
            minimumDepth: 4
        )
    }

    /// Why the item at an already resolved path may not be moved, or `nil`.
    ///
    /// Locations are compared twice. Path components cover locations that do not
    /// exist. Device and inode cover other spellings of one folder, such as a
    /// different letter case or a path under `/System/Volumes/Data`.
    func refusal(for path: ResolvedPath) -> CleanupRefusal? {
        let item = path.canonicalComponents
        let chain = path.prefixes.map { FileIdentity(atPath: $0) }
        let itemIdentity = chain.last ?? nil

        for location in protectedTrees.flatMap(ResolvedPath.spellings) {
            if item.starts(with: location.canonicalComponents) { return .protectedLocation }
            if let identity = FileIdentity(atPath: location.string), chain.contains(identity) {
                return .protectedLocation
            }
        }
        for location in protectedFolders.flatMap(ResolvedPath.spellings) {
            if item == location.canonicalComponents { return .protectedLocation }
            if let itemIdentity, FileIdentity(atPath: location.string) == itemIdentity {
                return .protectedLocation
            }
        }
        for location in (protectedTrees + protectedFolders).flatMap(ResolvedPath.spellings) {
            if location.canonicalComponents.starts(with: item) { return .containsProtectedLocation }
            if let itemIdentity,
               location.prefixes.dropLast().contains(where: { FileIdentity(atPath: $0) == itemIdentity }) {
                return .containsProtectedLocation
            }
        }
        if item.count == 2 && item[0] == "Volumes" { return .volumeRoot }
        if let itemIdentity, let parent = chain.dropLast().last ?? nil {
            do throws(CleanupRefusal) {
                if try isMountPoint(isVolume: isVolume(path.string),
                                    device: itemIdentity.device, parentDevice: parent.device) {
                    return .volumeRoot
                }
            } catch {
                return error
            }
        }
        if item.count < minimumDepth { return .tooShallow }

        let ancestors = chain.dropLast()
        let isEligible = allowedFolders.contains { folder in
            let literal = ResolvedPath.literal(folder)
            guard let identity = FileIdentity(atPath: literal) else { return false }
            return ancestors.contains(identity)
        }
        return isEligible ? nil : .notEligible
    }
}
