import Foundation

public enum ScanError: Error, Equatable {
    case rootIsNotADirectory(URL)
}

/// Measures a directory tree without reading file contents or changing anything.
///
/// - Symbolic links are counted and never followed, including inside the tree.
/// - Directories on a different volume than the root are not entered.
/// - A file with several hard links is counted once, in the first directory
///   where it is found, the same rule `du` uses.
/// - Dataless (cloud placeholder) directories are not listed, because listing
///   them makes the File Provider download their contents.
/// - Items that cannot be read are recorded in `ScanResult.issues` and the scan continues.
public struct DirectoryScanner: Sendable {
    public var largestFileLimit: Int

    public init(largestFileLimit: Int = 100) {
        precondition(largestFileLimit > 0, "largestFileLimit must be positive")
        self.largestFileLimit = largestFileLimit
    }

    private static let entryKeys: [URLResourceKey] = [
        .isDirectoryKey,
        .isSymbolicLinkKey,
        .fileSizeKey,
        .totalFileAllocatedSizeKey,
        .fileAllocatedSizeKey,
        .linkCountKey,
        .fileIdentifierKey,
    ]
    private static let entryKeySet = Set(entryKeys)
    private static let cancellationCheckInterval = 1024

    /// Scans `root`, following a symbolic link only if `root` itself is one.
    ///
    /// `@concurrent` keeps the traversal off the caller's actor, so a caller on
    /// the main actor does not block the UI while it awaits the result.
    ///
    /// - Throws: `CancellationError` if the task is cancelled,
    ///   `ScanError.rootIsNotADirectory`, or the Cocoa error for an unreadable root.
    @concurrent
    public func scan(_ root: URL) async throws -> ScanResult {
        try Task.checkCancellation()

        var root = root.resolvingSymlinksInPath()
        root.removeAllCachedResourceValues()
        let rootValues = try root.resourceValues(forKeys: [.isDirectoryKey, .volumeIdentifierKey])
        guard rootValues.isDirectory == true else {
            throw ScanError.rootIsNotADirectory(root)
        }
        let rootVolume = rootValues.volumeIdentifier

        var result = ScanResult(root: root)
        var countedHardLinks = Set<UInt64>()
        var largestFiles = LargestFiles(limit: largestFileLimit)
        // Depth first with an explicit stack: deep trees such as nested
        // node_modules must not exhaust the small stacks of concurrency threads.
        var pending: [(url: URL, index: Int)] = [(root, 0)]

        while let (directoryURL, directoryIndex) = pending.popLast() {
            try Task.checkCancellation()

            let entries: [URL]
            do {
                entries = try FileManager.default.contentsOfDirectory(
                    at: directoryURL,
                    includingPropertiesForKeys: Self.entryKeys,
                    options: []
                )
            } catch {
                result.issues.append(ScanIssue(url: directoryURL, kind: ScanIssue.Kind(error)))
                continue
            }

            for (offset, entry) in entries.enumerated() {
                if offset % Self.cancellationCheckInterval == 0 {
                    try Task.checkCancellation()
                }

                let values: URLResourceValues
                do {
                    values = try entry.resourceValues(forKeys: Self.entryKeySet)
                } catch {
                    result.issues.append(ScanIssue(url: entry, kind: ScanIssue.Kind(error)))
                    continue
                }

                if values.isSymbolicLink == true {
                    result.symbolicLinksSkipped += 1
                    continue
                }

                if values.isDirectory == true {
                    if let rootVolume, !Self.isOnVolume(entry, rootVolume) {
                        result.mountPointsSkipped += 1
                        continue
                    }
                    if Self.isDataless(entry) {
                        result.issues.append(ScanIssue(url: entry, kind: .skippedDataless))
                        continue
                    }
                    result.directories.append(DirectoryNode(name: entry.lastPathComponent, parentIndex: directoryIndex))
                    pending.append((entry, result.directories.count - 1))
                    continue
                }

                // The inode number identifies a file uniquely only within one
                // volume; that holds because other volumes are never entered.
                if let linkCount = values.linkCount, linkCount > 1, let inode = values.fileIdentifier {
                    guard countedHardLinks.insert(inode).inserted else {
                        result.hardLinkDuplicatesSkipped += 1
                        continue
                    }
                }

                let logicalSize = Int64(values.fileSize ?? 0)
                let allocatedSize = Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
                result.directories[directoryIndex].logicalSize += logicalSize
                result.directories[directoryIndex].allocatedSize += allocatedSize
                result.directories[directoryIndex].fileCount += 1
                largestFiles.consider(FileEntry(url: entry, logicalSize: logicalSize, allocatedSize: allocatedSize))
            }
        }

        // Every child has a higher index than its parent, so one pass in
        // reverse order adds each subtree into its parent after it is complete.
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

    private static func isOnVolume(_ url: URL, _ volume: any NSObjectProtocol) -> Bool {
        guard let identifier = try? url.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier else {
            return true
        }
        return identifier.isEqual(volume)
    }

    /// Uses `lstat` on the entry itself, which TN3150 documents as the way to
    /// detect `SF_DATALESS`. Its parent has already been listed, so no
    /// intermediate dataless directory can be materialized by this call.
    private static func isDataless(_ url: URL) -> Bool {
        var info = stat()
        let status = url.withUnsafeFileSystemRepresentation { path in
            path.map { lstat($0, &info) } ?? -1
        }
        return status == 0 && info.st_flags & UInt32(SF_DATALESS) != 0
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

    mutating func consider(_ entry: FileEntry) {
        guard entries.count < limit || entry.allocatedSize > threshold else { return }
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
