import Foundation

public enum ScanError: Error, Equatable {
    case rootIsNotADirectory(URL)
}

/// Measures a directory tree without reading file contents or changing anything.
///
/// - Symbolic links are counted and never followed, including inside the tree.
/// - Directories that are the root of another volume are not entered. This
///   checks `isVolume` as well as the device number, because the system and
///   Data volumes of an APFS volume group report the same `st_dev` (observed on
///   macOS 27.3), so a device check alone would let a scan of `/` walk into
///   `/System/Volumes/Data` and count every user file twice.
/// - A file with several hard links is counted once. Its size is attributed to
///   whichever of its directories is merged first, so folder and category
///   totals for such files can differ between scans; the overall total does not.
/// - Dataless (cloud placeholder) directories are not listed, because listing
///   them makes the File Provider download their contents.
/// - Items that cannot be read are recorded in `ScanResult.issues` and the scan continues.
/// - Directories in `excludedDirectories` are not entered or measured.
/// - Every counted file gets one category: the category of an enclosing app,
///   virtual machine or sparse bundle first, then the file's type, then the
///   innermost folder in `folderLabels`, then `.other`. Folders above the scan
///   root count too, up to the root's volume, so scanning a folder inside an
///   app gives the same answer as scanning the whole disk.
public struct DirectoryScanner: Sendable {
    public var largestFileLimit: Int
    /// Directories to skip, with everything inside them. Matched by device and
    /// inode, so a path through a firmlink or symbolic link still matches: an
    /// exclusion of `/Users/me/VMs` applies when scanning `/System/Volumes/Data`.
    /// Paths that do not exist or are not directories are ignored, and the
    /// scan root itself is always scanned.
    public var excludedDirectories: [URL]
    /// Categories for files whose type does not identify them, by folder.
    /// Matched by device and inode like `excludedDirectories`.
    public var folderLabels: [URL: FileCategory]
    /// Directories listed at the same time. File system calls block their
    /// thread, so this also bounds how many cooperative threads a scan occupies.
    public var parallelism: Int
    /// Minimum time between progress reports. A final report is always sent.
    public var progressInterval: Duration

    public init(
        largestFileLimit: Int = 100,
        excludedDirectories: [URL] = [],
        folderLabels: [URL: FileCategory] = FolderLabels.standard(),
        parallelism: Int = 8,
        progressInterval: Duration = .milliseconds(100)
    ) {
        precondition(largestFileLimit > 0, "largestFileLimit must be positive")
        precondition(parallelism > 0, "parallelism must be positive")
        self.largestFileLimit = largestFileLimit
        self.excludedDirectories = excludedDirectories
        self.folderLabels = folderLabels
        self.parallelism = parallelism
        self.progressInterval = progressInterval
    }

    /// Scans `root`, following a symbolic link only if `root` itself is one.
    ///
    /// `@concurrent` keeps the traversal off the caller's actor, so a caller on
    /// the main actor does not block the UI while it awaits the result. The
    /// `progress` closure is called on the scan's own executor, never the main actor.
    ///
    /// - Throws: `CancellationError` if the task is cancelled,
    ///   `ScanError.rootIsNotADirectory`, or the error for an unreadable root.
    @concurrent
    public func scan(_ root: URL, progress: (@Sendable (ScanProgress) -> Void)? = nil) async throws -> ScanResult {
        try Task.checkCancellation()

        var root = root.resolvingSymlinksInPath()
        root.removeAllCachedResourceValues()
        guard try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw ScanError.rootIsNotADirectory(root)
        }
        let rootDevice = try Self.status(of: root).st_dev
        let exclusions = Set(Self.identities(ofDirectories: excludedDirectories).keys)
        let labels = Self.identities(ofDirectories: folderLabels)
        let rootPlacement = Self.placement(of: root, labels: labels)

        var accumulator = ScanAccumulator(root: root, largestFileLimit: largestFileLimit)
        var pending = [WorkItem(url: root, index: 0, placement: rootPlacement)]
        let clock = ContinuousClock()
        var lastReport = clock.now
        let largestFileLimit = largestFileLimit

        try await withThrowingTaskGroup(of: DirectoryListing.self) { group in
            var running = 0
            while true {
                try Task.checkCancellation()
                while running < parallelism, let item = pending.popLast() {
                    group.addTask {
                        try Self.list(
                            item,
                            rootDevice: rootDevice,
                            exclusions: exclusions,
                            labels: labels,
                            largestFileLimit: largestFileLimit
                        )
                    }
                    running += 1
                }
                guard running > 0, let listing = try await group.next() else { break }
                running -= 1

                pending.append(contentsOf: accumulator.merge(listing))
                if let progress, clock.now - lastReport >= progressInterval {
                    progress(accumulator.progress(at: listing.url))
                    lastReport = clock.now
                }
            }
        }

        let result = accumulator.finish()
        progress?(accumulator.progress(at: root))
        return result
    }

    private static let entryKeys: [URLResourceKey] = [
        .isDirectoryKey,
        .isSymbolicLinkKey,
        .isVolumeKey,
        .fileSizeKey,
        .totalFileAllocatedSizeKey,
        .fileAllocatedSizeKey,
        .linkCountKey,
        .fileIdentifierKey,
    ]
    private static let entryKeySet = Set(entryKeys)
    private static let cancellationCheckInterval = 1024

    /// Lists one directory. Runs in a child task; touches no shared state.
    private static func list(
        _ item: WorkItem,
        rootDevice: dev_t,
        exclusions: Set<FileIdentity>,
        labels: [FileIdentity: FileCategory],
        largestFileLimit: Int
    ) throws -> DirectoryListing {
        try Task.checkCancellation()
        var listing = DirectoryListing(url: item.url, index: item.index, placement: item.placement)

        let entries: [URL]
        do {
            entries = try FileManager.default.contentsOfDirectory(
                at: item.url,
                includingPropertiesForKeys: entryKeys,
                options: []
            )
        } catch {
            listing.issues.append(ScanIssue(url: item.url, kind: ScanIssue.Kind(error)))
            return listing
        }

        var largestFiles = LargestFiles(limit: largestFileLimit)
        for (offset, entry) in entries.enumerated() {
            if offset % cancellationCheckInterval == 0 {
                try Task.checkCancellation()
            }

            let values: URLResourceValues
            do {
                values = try entry.resourceValues(forKeys: entryKeySet)
            } catch {
                listing.issues.append(ScanIssue(url: entry, kind: ScanIssue.Kind(error)))
                continue
            }

            if values.isSymbolicLink == true {
                listing.symbolicLinks += 1
                continue
            }

            if values.isDirectory == true {
                let info: stat
                do {
                    info = try status(of: entry)
                } catch {
                    listing.issues.append(ScanIssue(url: entry, kind: ScanIssue.Kind(error)))
                    continue
                }
                if values.isVolume == true || info.st_dev != rootDevice {
                    listing.mountPoints += 1
                } else if exclusions.contains(FileIdentity(info)) {
                    listing.excluded.append(entry)
                } else if info.st_flags & UInt32(SF_DATALESS) != 0 {
                    listing.issues.append(ScanIssue(url: entry, kind: .skippedDataless))
                } else {
                    let placement = item.placement.entering(entry, identity: FileIdentity(info), labels: labels)
                    listing.subdirectories.append(Subdirectory(url: entry, placement: placement))
                }
                continue
            }

            let logicalSize = Int64(values.fileSize ?? 0)
            var allocatedSize = Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
            // Foundation reports 0 for some transparently compressed files that
            // stat shows occupying blocks (observed in /Applications on macOS
            // 27.3). Asking stat only in that case keeps the extra system call
            // off the common path.
            if allocatedSize == 0, logicalSize > 0, let info = try? status(of: entry) {
                allocatedSize = Int64(info.st_blocks) * 512
            }
            let file = FileEntry(url: entry, logicalSize: logicalSize, allocatedSize: allocatedSize)
            // The inode number identifies a file uniquely only within one
            // device, and other volumes are never entered. The system and Data
            // volumes share a device number but use separate inode ranges
            // (system inodes are above 2^60 on macOS 27.3), so they cannot collide.
            if let linkCount = values.linkCount, linkCount > 1, let inode = values.fileIdentifier {
                listing.hardLinkedFiles.append(HardLinkedFile(inode: inode, entry: file))
                continue
            }
            listing.logicalSize += file.logicalSize
            listing.allocatedSize += file.allocatedSize
            listing.fileCount += 1
            let fileExtension = FileTypeClassifier.normalizedExtension(of: entry.pathExtension)
            listing.filesByExtension[fileExtension, default: SizeTotal()].add(logical: logicalSize, allocated: allocatedSize)
            largestFiles.consider(file)
        }

        // The global top N is always within the union of each directory's top N.
        listing.largestFiles = largestFiles.sortedEntries()
        return listing
    }

    /// Resolves exclusions and folder labels once per scan. Unlike entries met
    /// during traversal, these paths are followed through symbolic links,
    /// because they name directories the user or the app chose. Paths that are
    /// missing or not directories are dropped. When two paths reach the same
    /// directory, the longer path wins, so the result does not depend on
    /// dictionary order.
    private static func identities<Value>(ofDirectories directories: [URL: Value]) -> [FileIdentity: Value] {
        var identities: [FileIdentity: Value] = [:]
        let ordered = directories.sorted { ($0.key.path.count, $0.key.path) < ($1.key.path.count, $1.key.path) }
        for (url, value) in ordered {
            if let info = try? status(of: url, followingLinks: true), info.st_mode & S_IFMT == S_IFDIR {
                identities[FileIdentity(info)] = value
            }
        }
        return identities
    }

    /// The root's placement, built from the outermost folder inward. A volume
    /// root starts afresh, so `/System/Volumes/Data` does not inherit the
    /// label of `/System`, which belongs to the system volume.
    private static func placement(of root: URL, labels: [FileIdentity: FileCategory]) -> Placement {
        var placement = Placement()
        var directory = URL(fileURLWithPath: "/", isDirectory: true)
        for (offset, component) in root.pathComponents.enumerated() {
            if offset > 0 {
                directory = directory.appending(path: component, directoryHint: .isDirectory)
            }
            guard let info = try? status(of: directory, followingLinks: true) else { continue }
            if (try? directory.resourceValues(forKeys: [.isVolumeKey]).isVolume) == true {
                placement = Placement()
            }
            placement = placement.entering(directory, identity: FileIdentity(info), labels: labels)
        }
        return placement
    }

    private static func identities(ofDirectories urls: [URL]) -> [FileIdentity: Void] {
        identities(ofDirectories: Dictionary(urls.map { ($0, ()) }, uniquingKeysWith: { first, _ in first }))
    }

    /// `lstat` on the item itself unless `followingLinks`. `lstat` is what
    /// TN3150 documents for detecting `SF_DATALESS`; during traversal the
    /// parent has already been listed, so no intermediate dataless directory
    /// can be materialized by this call.
    fileprivate static func status(of url: URL, followingLinks: Bool = false) throws -> stat {
        var info = stat()
        let returnCode = url.withUnsafeFileSystemRepresentation { path in
            path.map { followingLinks ? stat($0, &info) : lstat($0, &info) } ?? -1
        }
        guard returnCode == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return info
    }
}

/// Identifies a file system object independently of the path used to reach it.
private struct FileIdentity: Hashable, Sendable {
    let device: dev_t
    let inode: ino_t

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
    }
}

/// What a directory's position in the tree says about its files' categories.
private struct Placement: Sendable {
    /// Set inside a bundle whose whole contents belong to one category.
    var forced: FileCategory?
    /// The innermost labelled folder, for files whose type is unknown.
    var fallback: FileCategory?

    func entering(_ directory: URL, identity: FileIdentity, labels: [FileIdentity: FileCategory]) -> Placement {
        if forced != nil { return self }
        let fileExtension = FileTypeClassifier.normalizedExtension(of: directory.pathExtension)
        if let rule = FileTypeClassifier.bundleRule(forExtension: fileExtension),
           rule.markers.contains(where: { (try? DirectoryScanner.status(of: directory.appending(path: $0))) != nil }) {
            return Placement(forced: rule.category)
        }
        if let label = labels[identity] {
            return Placement(fallback: label)
        }
        return self
    }
}

private struct WorkItem: Sendable {
    let url: URL
    let index: Int
    let placement: Placement
}

private struct Subdirectory: Sendable {
    let url: URL
    let placement: Placement
}

private struct HardLinkedFile: Sendable {
    let inode: UInt64
    let entry: FileEntry
}

/// What one child task found in one directory, before merging.
private struct DirectoryListing: Sendable {
    let url: URL
    let index: Int
    let placement: Placement
    var logicalSize: Int64 = 0
    var allocatedSize: Int64 = 0
    var fileCount = 0
    /// Files counted in this directory, by normalized extension. Turning
    /// extensions into categories is left to the coordinator, which owns the
    /// lookup cache.
    var filesByExtension: [String: SizeTotal] = [:]
    var largestFiles: [FileEntry] = []
    var hardLinkedFiles: [HardLinkedFile] = []
    var subdirectories: [Subdirectory] = []
    var issues: [ScanIssue] = []
    var symbolicLinks = 0
    var mountPoints = 0
    var excluded: [URL] = []
}

/// Owned by the coordinating task only, so it needs no synchronization.
private struct ScanAccumulator {
    private var result: ScanResult
    private var countedHardLinks = Set<UInt64>()
    private var largestFiles: LargestFiles
    private var classifier = FileTypeClassifier()
    private var directoriesScanned = 0
    private var filesFound = 0
    private var allocatedSizeFound: Int64 = 0

    init(root: URL, largestFileLimit: Int) {
        result = ScanResult(root: root)
        largestFiles = LargestFiles(limit: largestFileLimit)
    }

    /// Adds a listing's findings and returns its subdirectories as new work.
    /// Subdirectory nodes are appended here, after their parent's node, which
    /// keeps the parent-before-child order `finish()` relies on.
    mutating func merge(_ listing: DirectoryListing) -> [WorkItem] {
        directoriesScanned += 1
        add(logical: listing.logicalSize, allocated: listing.allocatedSize, files: listing.fileCount, to: listing.index)
        for (fileExtension, total) in listing.filesByExtension {
            let category = category(forExtension: fileExtension, in: listing.placement)
            result.categories[category, default: SizeTotal()].add(total)
        }
        // Most directories hold fewer files than the limit, so their whole
        // list arrives here. Only entries that can still enter the global list
        // are classified; the list is sorted, so the first refusal ends it.
        for var entry in listing.largestFiles {
            guard largestFiles.wouldKeep(allocatedSize: entry.allocatedSize) else { break }
            entry.category = category(of: entry.url, in: listing.placement)
            largestFiles.consider(entry)
        }

        for linked in listing.hardLinkedFiles {
            if countedHardLinks.insert(linked.inode).inserted {
                var entry = linked.entry
                entry.category = category(of: entry.url, in: listing.placement)
                add(logical: entry.logicalSize, allocated: entry.allocatedSize, files: 1, to: listing.index)
                result.categories[entry.category, default: SizeTotal()].add(logical: entry.logicalSize, allocated: entry.allocatedSize)
                largestFiles.consider(entry)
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
            return WorkItem(url: subdirectory.url, index: result.directories.count - 1, placement: subdirectory.placement)
        }
    }

    private mutating func category(forExtension fileExtension: String, in placement: Placement) -> FileCategory {
        placement.forced ?? classifier.category(forExtension: fileExtension) ?? placement.fallback ?? .other
    }

    private mutating func category(of file: URL, in placement: Placement) -> FileCategory {
        category(forExtension: FileTypeClassifier.normalizedExtension(of: file.pathExtension), in: placement)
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
        return result
    }

    private mutating func add(logical: Int64, allocated: Int64, files: Int, to index: Int) {
        result.directories[index].logicalSize += logical
        result.directories[index].allocatedSize += allocated
        result.directories[index].fileCount += files
        filesFound += files
        allocatedSizeFound += allocated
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

    func wouldKeep(allocatedSize: Int64) -> Bool {
        entries.count < limit || allocatedSize > threshold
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

extension ScanIssue.Kind {
    init(_ error: any Error) {
        let error = error as NSError
        let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError
        let posixCode: Int? = if error.domain == NSPOSIXErrorDomain {
            error.code
        } else if underlying?.domain == NSPOSIXErrorDomain {
            underlying?.code
        } else {
            nil
        }

        switch posixCode.map(Int32.init) {
        case EPERM: self = .notPermitted
        case EACCES: self = .accessDenied
        case ENOENT: self = .vanished
        default:
            if error.domain == NSCocoaErrorDomain, error.code == NSFileReadNoSuchFileError {
                self = .vanished
            } else {
                self = .other(domain: error.domain, code: error.code)
            }
        }
    }
}
