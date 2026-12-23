import Foundation
import Synchronization
@testable import StorageCouncilCleanup

struct OutsideTemporaryDirectory: Error {
    let path: String
}

/// Rejects any path that is not strictly inside the resolved temporary
/// directory, comparing path components. It shares no code with the module under
/// test, so a fault there cannot widen what tests may touch.
func requireTemporary(_ url: URL) throws {
    let temporary = resolvedComponents(FileManager.default.temporaryDirectory.path)
    let parent = resolvedComponents(url.deletingLastPathComponent().path)
    let path = parent.map { $0 + [url.lastPathComponent] } ?? []
    guard let temporary, temporary.count > 1,
          !url.pathComponents.contains(".."), !url.pathComponents.contains("."),
          path.count > temporary.count, path.starts(with: temporary)
    else { throw OutsideTemporaryDirectory(path: url.path) }
}

private func resolvedComponents(_ path: String) -> [String]? {
    guard let resolved = realpath(path, nil) else { return nil }
    defer { free(resolved) }
    return String(cString: resolved).split(separator: "/").map(String.init)
}

/// A temporary tree with `allowed`, `outside`, `protected` and `trash` folders.
struct Fixture {
    let root: URL

    init() throws {
        let temporary = ResolvedPath(existingOrLiteral: FileManager.default.temporaryDirectory).string
        root = URL(filePath: temporary).appending(path: "cleanup-\(UUID().uuidString)")
        try requireTemporary(root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        for name in ["allowed", "outside", "protected", "trash"] {
            try folder(name)
        }
    }

    func url(_ path: String) -> URL { root.appending(path: path) }

    var policy: CleanupPolicy {
        CleanupPolicy(
            allowedFolders: [url("allowed")],
            protectedTrees: [url("protected")],
            protectedFolders: [],
            minimumDepth: 1
        )
    }

    @discardableResult
    func folder(_ path: String) throws -> URL {
        var target = root
        for component in path.split(separator: "/") {
            target.append(path: String(component))
            try requireTemporary(target)
            if !FileManager.default.fileExists(atPath: target.path) {
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
            }
        }
        return url(path)
    }

    @discardableResult
    func file(_ path: String, _ contents: String = "data") throws -> URL {
        let target = url(path)
        try requireTemporary(target)
        var info = stat()
        if lstat(target.path, &info) == 0, info.st_mode & S_IFMT == S_IFLNK {
            throw OutsideTemporaryDirectory(path: target.path)
        }
        try Data(contents.utf8).write(to: target)
        return target
    }

    func link(_ path: String, to destination: URL) throws -> URL {
        let target = url(path)
        try requireTemporary(target)
        try FileManager.default.createSymbolicLink(at: target, withDestinationURL: destination)
        return target
    }

    func rename(_ source: String, to destination: String) throws {
        try requireTemporary(url(source))
        try requireTemporary(url(destination))
        try FileManager.default.moveItem(at: url(source), to: url(destination))
    }

    func exists(_ path: String) -> Bool {
        FileIdentity(atPath: url(path).path) != nil
    }

    func tearDown() {
        guard (try? requireTemporary(root)) != nil else { return }
        try? FileManager.default.removeItem(at: root)
    }
}

/// Moves items into the fixture's `trash` folder.
final class FakeTrashMover: TrashMover {
    private let trash: URL
    private let failing: Set<String>
    private let unavailable: Bool
    private let requested = Mutex<[String]>([])

    init(_ fixture: Fixture, failing: Set<String> = [], unavailable: Bool = false) {
        trash = fixture.url("trash")
        self.failing = failing
        self.unavailable = unavailable
    }

    var requestedNames: [String] { requested.withLock { $0 } }

    func moveToTrash(_ url: URL) throws -> URL? {
        requested.withLock { $0.append(url.lastPathComponent) }
        if unavailable { throw TrashUnavailableError() }
        if failing.contains(url.lastPathComponent) { throw CocoaError(.fileWriteNoPermission) }
        let destination = trash.appending(path: "\(UUID().uuidString)-\(url.lastPathComponent)")
        try requireTemporary(url)
        try requireTemporary(destination)
        try FileManager.default.moveItem(at: url, to: destination)
        return destination
    }
}
