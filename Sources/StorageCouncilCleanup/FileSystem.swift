import Foundation

/// Identifies a file system object however its path is spelled.
struct FileIdentity: Hashable, Sendable {
    let device: dev_t
    let inode: ino_t

    init(device: dev_t, inode: ino_t) {
        self.device = device
        self.inode = inode
    }

    /// The object at the path itself. A symbolic link is not followed.
    init?(atPath path: String) {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        self.init(device: info.st_dev, inode: info.st_ino)
    }
}

/// What must stay the same between planning and moving.
struct Fingerprint: Equatable, Sendable {
    let identity: FileIdentity
    let type: mode_t
    let size: off_t
    let modified: Timestamp
    let changed: Timestamp
    let allocatedSize: Int64

    struct Timestamp: Equatable, Sendable {
        let seconds: Int
        let nanoseconds: Int
    }

    init(_ info: stat) {
        identity = FileIdentity(device: info.st_dev, inode: info.st_ino)
        type = info.st_mode & S_IFMT
        size = info.st_size
        modified = Timestamp(seconds: info.st_mtimespec.tv_sec, nanoseconds: info.st_mtimespec.tv_nsec)
        changed = Timestamp(seconds: info.st_ctimespec.tv_sec, nanoseconds: info.st_ctimespec.tv_nsec)
        allocatedSize = Int64(info.st_blocks) * 512
    }

    init(atPath path: String) throws(CleanupRefusal) {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            throw errno == ENOENT || errno == ENOTDIR ? .missing : .unreadable
        }
        self.init(info)
    }
}

/// An absolute path whose parent folders contain no symbolic links. The last
/// component is kept as given, so a link there stays visible to `lstat`.
struct ResolvedPath: Equatable, Sendable {
    let components: [String]

    var string: String { "/" + components.joined(separator: "/") }

    /// The components with the Data volume's mount point removed, because
    /// firmlinks show the same folders at both paths.
    var canonicalComponents: [String] {
        let dataVolume = ["System", "Volumes", "Data"]
        guard components.count > dataVolume.count, components.starts(with: dataVolume) else {
            return components
        }
        return Array(components.dropFirst(dataVolume.count))
    }

    /// Every path from the root to the item, both included.
    var prefixes: [String] {
        ["/"] + components.indices.map { "/" + components[...$0].joined(separator: "/") }
    }

    private init(components: [String]) {
        self.components = components
    }

    init(_ url: URL) throws(CleanupRefusal) {
        let path = Self.literal(url)
        var parts = path.split(separator: "/").map(String.init)
        guard url.isFileURL, path.hasPrefix("/"), !path.utf8.contains(0),
              !parts.contains("."), !parts.contains("..")
        else {
            throw .invalidPath
        }
        guard let name = parts.popLast() else {
            self.init(components: [])
            return
        }
        guard let parent = Self.realPath("/" + parts.joined(separator: "/")) else { throw .missing }
        let resolved = ResolvedPath(components: parent.split(separator: "/").map(String.init))
        self.init(components: resolved.usualSpelling + [name])
    }

    /// `realpath` keeps the Data volume's mount point in a path. It is dropped
    /// when the shorter path is the same folder, so that `/System` above it is
    /// not mistaken for a parent of the user's files.
    private var usualSpelling: [String] {
        let shorter = ResolvedPath(components: canonicalComponents)
        guard shorter.components != components,
              let identity = FileIdentity(atPath: string),
              FileIdentity(atPath: shorter.string) == identity
        else { return components }
        return shorter.components
    }

    /// For policy locations, which may be links or may not exist.
    init(existingOrLiteral url: URL) {
        let literal = Self.literal(url)
        let path = Self.realPath(literal) ?? literal
        self.init(components: path.split(separator: "/").map(String.init))
    }

    /// A protected location that is itself a link covers both the link and
    /// its target.
    static func spellings(_ url: URL) -> [ResolvedPath] {
        let target = ResolvedPath(existingOrLiteral: url)
        guard let link = try? ResolvedPath(url), link != target else { return [target] }
        return [target, link]
    }

    static func literal(_ url: URL) -> String {
        let path = url.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

/// A mount point shows as a volume or as a change of device from its parent.
/// When the system cannot say whether it is a volume, it is not treated as
/// an ordinary folder.
func isMountPoint(isVolume: Bool?, device: dev_t, parentDevice: dev_t) throws(CleanupRefusal) -> Bool {
    if device != parentDevice { return true }
    guard let isVolume else { throw .unreadable }
    return isVolume
}

func isVolume(_ path: String) -> Bool? {
    try? URL(filePath: path).resourceValues(forKeys: [.isVolumeKey]).isVolume
}

/// Records every entry inside a folder, keyed by relative path. Links are
/// recorded and not followed. Throws instead of returning a partial record.
func contentsRecord(ofFolder path: String, device: dev_t) throws(CleanupRefusal) -> [String: Fingerprint] {
    var record: [String: Fingerprint] = [:]
    var pending = [""]
    while let folder = pending.popLast() {
        let folderPath = folder.isEmpty ? path : path + "/" + folder
        for name in try entryNames(ofFolder: folderPath) {
            let relative = folder.isEmpty ? name : folder + "/" + name
            let entry = try Fingerprint(atPath: path + "/" + relative)
            record[relative] = entry
            if entry.type == S_IFDIR {
                if try isMountPoint(isVolume: isVolume(path + "/" + relative),
                                    device: entry.identity.device, parentDevice: device) {
                    throw .containsVolume
                }
                pending.append(relative)
            }
        }
    }
    return record
}

private func entryNames(ofFolder path: String) throws(CleanupRefusal) -> [String] {
    // Refuses a folder swapped for a link since it was examined.
    let descriptor = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    guard descriptor >= 0 else { throw .unreadable }
    guard let stream = fdopendir(descriptor) else {
        close(descriptor)
        throw .unreadable
    }
    defer { closedir(stream) }

    var names: [String] = []
    while true {
        errno = 0
        guard let entry = readdir(stream) else { break }
        // A record is only as long as its name, so the fixed size `d_name`
        // array must not be copied as a whole.
        let start = UnsafeRawPointer(entry) + MemoryLayout<dirent>.offset(of: \dirent.d_name)!
        let bytes = UnsafeRawBufferPointer(start: start, count: Int(entry.pointee.d_namlen))
        let name = String(decoding: bytes, as: UTF8.self)
        if name != "." && name != ".." { names.append(name) }
    }
    guard errno == 0 else { throw .unreadable }
    return names
}
