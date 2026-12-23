import Foundation

struct WorkItem: Sendable {
    let url: URL
    let index: Int
    let placement: Placement
}

struct Subdirectory: Sendable {
    let url: URL
    let placement: Placement
}

struct HardLinkedFile: Sendable {
    let inode: UInt64
    let entry: FileEntry
}

/// Files of one directory that share a normalized extension.
struct ExtensionGroup: Sendable {
    var total = SizeTotal()
    /// The group's largest files, descending, bounded by the scan's limit.
    var largestFiles: [FileEntry] = []
}

/// What one child task found in one directory, before merging.
struct DirectoryListing: Sendable {
    let url: URL
    let index: Int
    let placement: Placement
    var logicalSize: Int64 = 0
    var allocatedSize: Int64 = 0
    var fileCount = 0
    /// Files counted in this directory, by normalized extension. Turning
    /// extensions into categories is left to the coordinator, which owns the
    /// lookup cache.
    var filesByExtension: [String: ExtensionGroup] = [:]
    var hardLinkedFiles: [HardLinkedFile] = []
    var subdirectories: [Subdirectory] = []
    var issues: [ScanIssue] = []
    var symbolicLinks = 0
    var mountPoints = 0
    var excluded: [URL] = []
}

/// Owned by the coordinating task only, so it needs no synchronization.
struct ScanAccumulator {
    private var result: ScanResult
    private let largestFileLimit: Int
    private var countedHardLinks = Set<UInt64>()
    private var largestFiles: LargestFiles
    private var classifier = FileTypeClassifier()
    /// Files reported one by one in each category's item list.
    private var categoryFiles: [FileCategory: LargestFiles] = [:]
    /// Folder items: each category's totals by directory index.
    private var categoryFolders: [FileCategory: [Int: SizeTotal]] = [:]
    /// The URL of every directory that is an item, as listing returned it.
    /// Paths rebuilt from node names would differ in form from the listed
    /// file paths, such as /System/Volumes/Data/Users against /Users.
    private var itemURLs: [Int: URL] = [:]
    private var directoriesScanned = 0
    private var filesFound = 0
    private var allocatedSizeFound: Int64 = 0

    init(root: URL, largestFileLimit: Int) {
        result = ScanResult(root: root)
        self.largestFileLimit = largestFileLimit
        largestFiles = LargestFiles(limit: largestFileLimit)
    }

    /// The root's work item. A root that is an item, or lies inside one, is
    /// an item itself: scanning `Caches/AppA/sub` lists `sub` as the item.
    mutating func rootItem(placement: Placement) -> WorkItem {
        workItem(url: result.root, index: 0, placement: placement)
    }

    /// Adds a listing's findings and returns its subdirectories as new work.
    /// Subdirectory nodes are appended here, after their parent's node, which
    /// keeps the parent-before-child order `finish()` relies on.
    mutating func merge(_ listing: DirectoryListing) -> [WorkItem] {
        directoriesScanned += 1
        let emptyFileList = LargestFiles(limit: largestFileLimit)
        add(logical: listing.logicalSize, allocated: listing.allocatedSize, files: listing.fileCount, to: listing.index)
        for (fileExtension, group) in listing.filesByExtension {
            let (category, owner) = classify(extension: fileExtension, in: listing.placement)
            result.categories[category, default: SizeTotal()].add(group.total)
            if let owner {
                categoryFolders[category, default: [:]][owner, default: SizeTotal()].add(group.total)
            } else {
                categoryFiles[category, default: emptyFileList].consider(sorted: group.largestFiles, as: category)
            }
            largestFiles.consider(sorted: group.largestFiles, as: category)
        }

        for linked in listing.hardLinkedFiles {
            if countedHardLinks.insert(linked.inode).inserted {
                let entry = linked.entry
                let fileExtension = FileTypeClassifier.normalizedExtension(of: entry.url.pathExtension)
                let (category, owner) = classify(extension: fileExtension, in: listing.placement)
                add(logical: entry.logicalSize, allocated: entry.allocatedSize, files: 1, to: listing.index)
                result.categories[category, default: SizeTotal()].add(logical: entry.logicalSize, allocated: entry.allocatedSize)
                if let owner {
                    categoryFolders[category, default: [:]][owner, default: SizeTotal()]
                        .add(logical: entry.logicalSize, allocated: entry.allocatedSize)
                } else {
                    categoryFiles[category, default: emptyFileList].consider(entry, as: category)
                }
                largestFiles.consider(entry, as: category)
            } else {
                result.hardLinkDuplicatesSkipped += 1
            }
        }

        result.issues.append(contentsOf: listing.issues)
        result.symbolicLinksSkipped += listing.symbolicLinks
        result.mountPointsSkipped += listing.mountPoints
        result.excludedDirectories.append(contentsOf: listing.excluded)

        return listing.subdirectories.map { subdirectory in
            result.directories.append(DirectoryNode(name: subdirectory.url.lastPathComponent, parentIndex: listing.index))
            return workItem(url: subdirectory.url, index: result.directories.count - 1, placement: subdirectory.placement)
        }
    }

    func progress(at directory: URL) -> ScanProgress {
        ScanProgress(
            directoriesScanned: directoriesScanned,
            filesFound: filesFound,
            allocatedSizeFound: allocatedSizeFound,
            issueCount: result.issues.count,
            currentDirectory: directory
        )
    }

    /// Every child has a higher index than its parent, so one pass in reverse
    /// order adds each subtree into its parent after the subtree is complete.
    mutating func finish() -> ScanResult {
        for index in result.directories.indices.reversed() {
            guard let parent = result.directories[index].parentIndex else { continue }
            let child = result.directories[index]
            result.directories[parent].logicalSize += child.logicalSize
            result.directories[parent].allocatedSize += child.allocatedSize
            result.directories[parent].fileCount += child.fileCount
        }
        result.largestFiles = largestFiles.sortedEntries()

        for category in Set(categoryFiles.keys).union(categoryFolders.keys) {
            let files = (categoryFiles[category]?.sortedEntries() ?? []).map { file in
                var size = SizeTotal()
                size.add(logical: file.logicalSize, allocated: file.allocatedSize)
                return CategoryItem(url: file.url, kind: .file, size: size)
            }
            let folders = (categoryFolders[category] ?? [:]).map { index, size in
                CategoryItem(url: itemURLs[index] ?? result.url(ofDirectoryAt: index), kind: .folder, size: size)
            }
            result.largestItems[category] = Array((files + folders).sorted(by: Self.isOrderedBefore).prefix(largestFileLimit))
        }
        return result
    }

    /// The file's category, and the directory index of the folder item it
    /// belongs to, or `nil` when it is listed as a file of its own. A file
    /// joins a folder item when the folder decided its category, or when its
    /// type gives the same category the folder would have, such as a library
    /// inside a developer tool folder.
    private mutating func classify(extension fileExtension: String, in placement: Placement) -> (FileCategory, Int?) {
        let category: FileCategory
        let fromFolder: Bool
        if let forced = placement.forced {
            (category, fromFolder) = (forced, true)
        } else if let typed = classifier.category(forExtension: fileExtension) {
            (category, fromFolder) = (typed, typed == placement.fallback)
        } else if let fallback = placement.fallback {
            (category, fromFolder) = (fallback, true)
        } else {
            (category, fromFolder) = (.other, false)
        }
        guard fromFolder, case .directory(let index) = placement.group else { return (category, nil) }
        return (category, index)
    }

    private mutating func add(logical: Int64, allocated: Int64, files: Int, to index: Int) {
        result.directories[index].logicalSize += logical
        result.directories[index].allocatedSize += allocated
        result.directories[index].fileCount += files
        filesFound += files
        allocatedSizeFound += allocated
    }

    /// Gives a directory that starts an item its index, and records its URL.
    private mutating func workItem(url: URL, index: Int, placement: Placement) -> WorkItem {
        guard placement.group == .startsHere else { return WorkItem(url: url, index: index, placement: placement) }
        var placement = placement
        placement.group = .directory(index: index)
        itemURLs[index] = url
        return WorkItem(url: url, index: index, placement: placement)
    }

    private static func isOrderedBefore(_ lhs: CategoryItem, _ rhs: CategoryItem) -> Bool {
        if lhs.size.allocatedSize != rhs.size.allocatedSize {
            return lhs.size.allocatedSize > rhs.size.allocatedSize
        }
        return lhs.url.path < rhs.url.path
    }
}

/// Keeps the `limit` largest files without sorting every file seen: entries
/// accumulate up to twice the limit, then the list is sorted and cut back.
struct LargestFiles {
    let limit: Int
    private var entries: [FileEntry] = []
    private var threshold = Int64.min

    init(limit: Int) {
        self.limit = limit
    }

    /// A file the same size as the current cutoff is refused, so which of
    /// several equal files at the boundary is kept depends on arrival order.
    func wouldKeep(allocatedSize: Int64) -> Bool {
        entries.count < limit || allocatedSize > threshold
    }

    mutating func consider(_ entry: FileEntry, as category: FileCategory) {
        guard wouldKeep(allocatedSize: entry.allocatedSize) else { return }
        var entry = entry
        entry.category = category
        consider(entry)
    }

    /// Considers entries sorted by descending size, so the first one refused
    /// ends the pass. Only entries that are kept get `category`, which keeps
    /// the work for the many files that are refused to one comparison.
    mutating func consider(sorted entries: [FileEntry], as category: FileCategory) {
        for var entry in entries {
            guard wouldKeep(allocatedSize: entry.allocatedSize) else { break }
            entry.category = category
            consider(entry)
        }
    }

    mutating func consider(_ entry: FileEntry) {
        guard wouldKeep(allocatedSize: entry.allocatedSize) else { return }
        entries.append(entry)
        if entries.count >= limit * 2 {
            trim()
        }
    }

    func sortedEntries() -> [FileEntry] {
        Array(entries.sorted(by: Self.isOrderedBefore).prefix(limit))
    }

    private mutating func trim() {
        entries = sortedEntries()
        threshold = entries.count == limit ? entries[limit - 1].allocatedSize : .min
    }

    private static func isOrderedBefore(_ lhs: FileEntry, _ rhs: FileEntry) -> Bool {
        if lhs.allocatedSize != rhs.allocatedSize {
            return lhs.allocatedSize > rhs.allocatedSize
        }
        return lhs.url.path < rhs.url.path
    }
}
