import Foundation

/// Identifies a file system object independently of the path used to reach it.
struct FileIdentity: Hashable, Sendable {
    let device: dev_t
    let inode: ino_t

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
    }
}

/// What a directory's position in the tree says about its files: which
/// category they can fall back to, and which item they belong to when a
/// category is listed item by item.
struct Placement: Sendable, Equatable {
    /// The folder whose files are reported together as one item.
    enum Group: Sendable, Equatable {
        /// Files are reported one by one.
        case none
        /// The directory is a labelled folder: each of its subdirectories is
        /// an item, such as one app's folder inside Caches, unless it is a
        /// bundle or a labelled folder itself.
        case childrenStartGroups
        /// The directory is an item itself. The coordinator replaces this
        /// with `.directory` once the directory has an index.
        case startsHere
        case directory(index: Int)
    }

    /// Set inside a bundle whose whole contents belong to one category.
    var forced: FileCategory?
    /// The category of the innermost labelled folder, or of a nested cache or
    /// log folder inside app data. Files whose type is unknown take it, and
    /// files whose type gives the same category join the folder's item.
    var fallback: FileCategory?
    var group: Group = .none

    func entering(_ directory: URL, identity: FileIdentity, labels: [FileIdentity: FileCategory]) -> Placement {
        if forced != nil { return self }
        let fileExtension = FileTypeClassifier.normalizedExtension(of: directory.pathExtension)
        if let rule = FileTypeClassifier.bundleRule(forExtension: fileExtension),
           rule.markers.contains(where: { (try? DirectoryScanner.status(of: directory.appending(path: $0))) != nil }) {
            return Placement(forced: rule.category, group: .startsHere)
        }
        if let label = labels[identity] {
            return Placement(fallback: label, group: .childrenStartGroups)
        }
        var next = self
        if next.group == .childrenStartGroups {
            next.group = .startsHere
        }
        if fallback == .appData, let nested = Self.nestedLabel(of: directory) {
            next.fallback = nested
        }
        return next
    }

    /// Inside app data, any `Library/Caches` or `Data/tmp` folder counts as
    /// caches and any `Library/Logs` folder as logs. This covers sandboxed
    /// containers (`Data/Library/Caches`), group containers
    /// (`group.x/Library/Caches`) and apps that copy that layout under
    /// Application Support. The item stays the app's folder, so the cache is
    /// listed under the app's name.
    private static func nestedLabel(of directory: URL) -> FileCategory? {
        let name = directory.lastPathComponent
        guard name == "Caches" || name == "Logs" || name == "tmp" else { return nil }
        switch (name, directory.deletingLastPathComponent().lastPathComponent) {
        case ("Caches", "Library"), ("tmp", "Data"): return .caches
        case ("Logs", "Library"): return .logs
        default: return nil
        }
    }
}
