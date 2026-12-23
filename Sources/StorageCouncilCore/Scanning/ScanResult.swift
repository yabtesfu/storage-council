import Foundation

/// Totals for one directory and everything beneath it.
public struct DirectoryNode: Sendable, Equatable {
    public let name: String
    /// Index of the parent in `ScanResult.directories`; `nil` only for the scan root.
    public let parentIndex: Int?
    public internal(set) var logicalSize: Int64 = 0
    public internal(set) var allocatedSize: Int64 = 0
    public internal(set) var fileCount: Int = 0
}

public struct FileEntry: Sendable, Equatable {
    public let url: URL
    public let logicalSize: Int64
    public let allocatedSize: Int64
    public internal(set) var category: FileCategory = .other
}

/// One entry in a category's list of largest items: a file, or a folder whose
/// files in that category are reported together, such as an app bundle or one
/// app's folder inside Caches.
public struct CategoryItem: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case file
        case folder
    }

    public let url: URL
    public let kind: Kind
    /// For a folder, only its files in this category: an app's cache folder
    /// listed under Caches leaves out the images inside it, which are listed
    /// under Images.
    public let size: SizeTotal
}

/// An item the scanner could not measure. The scan continues past every issue.
public struct ScanIssue: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// `EPERM`: usually privacy protection (TCC) or SIP. Full Disk Access may help.
        case notPermitted
        /// `EACCES`: Unix permissions deny access, such as another user's folder.
        case accessDenied
        /// The item disappeared between being listed and being read.
        case vanished
        /// A cloud placeholder directory. Listing it would download its contents.
        case skippedDataless
        case other(domain: String, code: Int)
    }

    public let url: URL
    public let kind: Kind
}

public struct ScanResult: Sendable {
    /// The scanned directory, with symbolic links in its own path resolved.
    /// Foundation also shortens firmlinked paths, so a scan of
    /// `/System/Volumes/Data/Users` reports its root as `/Users`.
    public let root: URL
    /// Index 0 is the root, and every parent precedes its children.
    public internal(set) var directories: [DirectoryNode]
    /// Largest files by allocated size, descending. Bounded by `DirectoryScanner.largestFileLimit`.
    public internal(set) var largestFiles: [FileEntry] = []
    public internal(set) var issues: [ScanIssue] = []
    /// Extra hard link names of files whose storage was already counted.
    public internal(set) var hardLinkDuplicatesSkipped = 0
    public internal(set) var symbolicLinksSkipped = 0
    /// Roots of other volumes found inside the tree, which are not entered.
    public internal(set) var mountPointsSkipped = 0
    /// Directories skipped because they matched `DirectoryScanner.excludedDirectories`.
    public internal(set) var excludedDirectories: [URL] = []
    /// Space by category. Every counted file is in exactly one category, so
    /// these add up to the root's totals.
    public internal(set) var categories: [FileCategory: SizeTotal] = [:]
    /// Each category's largest items by allocated size, descending. Bounded
    /// by `DirectoryScanner.largestFileLimit` per category.
    public internal(set) var largestItems: [FileCategory: [CategoryItem]] = [:]

    init(root: URL) {
        self.root = root
        self.directories = [DirectoryNode(name: root.lastPathComponent, parentIndex: nil)]
    }

    public var totalLogicalSize: Int64 { directories[0].logicalSize }
    public var totalAllocatedSize: Int64 { directories[0].allocatedSize }
    public var totalFileCount: Int { directories[0].fileCount }

    /// Reconstructs a directory's URL. Paths are not stored per node to keep
    /// memory proportional to the number of directories, not their path lengths.
    public func url(ofDirectoryAt index: Int) -> URL {
        var names: [String] = []
        var current = index
        while let parent = directories[current].parentIndex {
            names.append(directories[current].name)
            current = parent
        }
        return names.reversed().reduce(root) { $0.appending(path: $1, directoryHint: .isDirectory) }
    }
}
