import Foundation
import Synchronization
import StorageCouncilCleanup
@testable import StorageCouncilUI

struct OutsideTemporaryDirectory: Error {
    let path: String
}

/// Rejects any path that is not strictly inside the resolved temporary
/// directory, comparing resolved path components. It shares no code with the
/// code under test, so a fault there cannot widen what tests may touch.
func requireTemporary(_ url: URL) throws {
    let temporary = resolvedComponents(FileManager.default.temporaryDirectory.path)
    let parent = resolvedComponents(url.deletingLastPathComponent().path)
    let path = parent.map { $0 + [url.lastPathComponent] } ?? []
    guard let temporary, temporary.count > 2,
          !url.pathComponents.contains(".."), !url.pathComponents.contains("."),
          path.count > temporary.count, path.starts(with: temporary)
    else { throw OutsideTemporaryDirectory(path: url.path) }
}

/// Rejects a path that is not strictly inside `folder`, by resolved components.
func requireInside(_ url: URL, _ folder: URL) throws {
    let parent = resolvedComponents(url.deletingLastPathComponent().path)
    let path = parent.map { $0 + [url.lastPathComponent] } ?? []
    guard let folder = resolvedComponents(folder.path), path.count > folder.count, path.starts(with: folder)
    else { throw OutsideTemporaryDirectory(path: url.path) }
}

private func resolvedComponents(_ path: String) -> [String]? {
    guard let resolved = realpath(path, nil) else { return nil }
    defer { free(resolved) }
    return String(cString: resolved).split(separator: "/").map(String.init)
}

/// A temporary tree with `allowed`, `outside`, `protected` and `trash`
/// folders. `root` keeps the temporary directory's own spelling, which on
/// macOS differs from its resolved path, as a scan URL can differ from the
/// engine's.
final class CleanupFixture {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "CleanupUITests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try requireTemporary(root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        for name in ["allowed", "outside", "protected", "trash"] {
            try folder(name)
        }
    }

    deinit {
        guard (try? requireTemporary(root)) != nil, root.lastPathComponent.hasPrefix("CleanupUITests-") else { return }
        try? FileManager.default.removeItem(at: root)
    }

    func url(_ path: String) -> URL { root.appending(path: path) }

    /// Protects `protected`; the model supplies the allowed folders.
    var basePolicy: CleanupPolicy {
        CleanupPolicy(allowedFolders: [], protectedTrees: [url("protected")], protectedFolders: [], minimumDepth: 1)
    }

    @discardableResult
    func folder(_ path: String) throws -> URL {
        var target = root
        for component in path.split(separator: "/") {
            target.append(path: String(component), directoryHint: .isDirectory)
            try requireTemporary(target)
            if !FileManager.default.fileExists(atPath: target.path) {
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
            }
        }
        return target
    }

    @discardableResult
    func file(_ path: String, bytes: Int = 10_000) throws -> URL {
        let target = url(path)
        try requireTemporary(target)
        var info = stat()
        if lstat(target.path, &info) == 0, info.st_mode & S_IFMT == S_IFLNK {
            throw OutsideTemporaryDirectory(path: target.path)
        }
        try Data(repeating: 0x41, count: bytes).write(to: target)
        return target
    }

    func exists(_ path: String) -> Bool {
        var info = stat()
        return lstat(url(path).path, &info) == 0
    }

    func candidate(_ path: String) -> CleanupCandidate {
        let url = url(path)
        return CleanupCandidate(url: url, name: url.lastPathComponent, location: url.deletingLastPathComponent().path)
    }
}

/// Moves items into the fixture's `trash` folder. Never calls the real Trash.
final class FakeTrashMover: TrashMover {
    private let root: URL
    private let trash: URL
    private let failing: Set<String>
    private let unavailable: Bool
    /// When set, each move waits for a signal, so a test can act mid-move.
    private let gate: DispatchSemaphore?
    private let requested = Mutex<[String]>([])

    init(_ fixture: CleanupFixture, failing: Set<String> = [], unavailable: Bool = false, gate: DispatchSemaphore? = nil) {
        root = fixture.root
        trash = fixture.url("trash")
        self.failing = failing
        self.unavailable = unavailable
        self.gate = gate
    }

    var requestedNames: [String] { requested.withLock { $0 } }

    func moveToTrash(_ url: URL) throws -> URL? {
        requested.withLock { $0.append(url.lastPathComponent) }
        gate?.wait()
        if unavailable { throw TrashUnavailableError() }
        if failing.contains(url.lastPathComponent) { throw CocoaError(.fileWriteNoPermission) }
        let destination = trash.appending(path: "\(UUID().uuidString)-\(url.lastPathComponent)")
        try requireTemporary(url)
        try requireTemporary(destination)
        try requireInside(url, root)
        try requireInside(destination, root)
        try FileManager.default.moveItem(at: url, to: destination)
        return destination
    }
}

/// Holds each plan until the test opens it, so a test can act while a check
/// is under way.
actor PlanGate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func open() {
        isOpen = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}

final class InMemoryCleanupFolders: CleanupFolderStore {
    private let stored: Mutex<[URL]>

    init(_ folders: [URL] = []) {
        stored = Mutex(folders)
    }

    var saved: [URL] { stored.withLock { $0 } }

    func load() -> [URL] { saved }
    func save(_ folders: [URL]) { stored.withLock { $0 = folders } }
}

extension CleanupModel {
    var proposal: CleanupProposal? {
        if case .confirming(let proposal)? = stage { proposal } else { nil }
    }

    var summary: CleanupSummary? {
        if case .finished(let summary)? = stage { summary } else { nil }
    }
}
