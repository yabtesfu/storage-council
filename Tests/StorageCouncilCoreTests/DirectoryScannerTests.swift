import Foundation
import Testing
@testable import StorageCouncilCore

@Suite struct DirectoryScannerTests {
    @Test func sumsRegularAndHiddenFiles() async throws {
        let fixture = try TemporaryDirectory()
        try fixture.write("a.bin", bytes: 10_000)
        try fixture.write(".hidden", bytes: 5_000)
        try fixture.write("sub/b.bin", bytes: 20_000)

        let result = try await DirectoryScanner().scan(fixture.url)

        #expect(result.totalLogicalSize == 35_000)
        #expect(result.totalAllocatedSize >= 35_000)
        #expect(result.totalFileCount == 3)
        #expect(result.issues.isEmpty)
    }

    @Test func aggregatesNestedDirectoryTotals() async throws {
        let fixture = try TemporaryDirectory()
        try fixture.write("sub/b.bin", bytes: 20_000)
        try fixture.write("sub/deeper/c.bin", bytes: 30_000)

        let result = try await DirectoryScanner().scan(fixture.url)

        let sub = try #require(result.directories.firstIndex { $0.name == "sub" })
        let deeper = try #require(result.directories.firstIndex { $0.name == "deeper" })
        #expect(result.directories[sub].logicalSize == 50_000)
        #expect(result.directories[sub].fileCount == 2)
        #expect(result.directories[deeper].logicalSize == 30_000)
        #expect(result.url(ofDirectoryAt: deeper).path.hasSuffix("/sub/deeper"))
    }

    @Test func reportsSparseFileAllocationSeparately() async throws {
        let fixture = try TemporaryDirectory()
        try fixture.makeSparseFile("sparse.img", logicalSize: 1 << 30)

        let result = try await DirectoryScanner().scan(fixture.url)

        #expect(result.totalLogicalSize == 1 << 30)
        #expect(result.totalAllocatedSize < 1 << 20)
    }

    @Test func countsHardLinkedFileOnce() async throws {
        let fixture = try TemporaryDirectory()
        try fixture.write("original.bin", bytes: 100_000)
        try fixture.hardLink("original.bin", as: "link-1.bin")
        try fixture.hardLink("original.bin", as: "sub/link-2.bin")

        let result = try await DirectoryScanner().scan(fixture.url)

        #expect(result.totalLogicalSize == 100_000)
        #expect(result.totalFileCount == 1)
        #expect(result.hardLinkDuplicatesSkipped == 2)
    }

    @Test func doesNotFollowSymbolicLinks() async throws {
        let fixture = try TemporaryDirectory()
        let outside = try TemporaryDirectory()
        try outside.write("large.bin", bytes: 1_000_000)
        try fixture.symlink("to-outside", pointingTo: outside.url)
        try fixture.symlink("loop", pointingTo: fixture.url)

        let result = try await DirectoryScanner().scan(fixture.url)

        #expect(result.totalLogicalSize == 0)
        #expect(result.symbolicLinksSkipped == 2)
        #expect(result.directories.count == 1)
    }

    @Test(.disabled(if: getuid() == 0, "root bypasses Unix permissions"))
    func recordsUnreadableDirectoryAndContinues() async throws {
        let fixture = try TemporaryDirectory()
        try fixture.write("locked/hidden.bin", bytes: 10_000)
        try fixture.write("open/visible.bin", bytes: 7_000)
        try fixture.setPermissions("locked", 0o000)
        defer { try? fixture.setPermissions("locked", 0o755) }

        let result = try await DirectoryScanner().scan(fixture.url)

        #expect(result.totalLogicalSize == 7_000)
        #expect(result.issues.count == 1)
        #expect(result.issues.first?.kind == .accessDenied)
        #expect(result.issues.first?.url.lastPathComponent == "locked")
    }

    @Test func keepsLargestFilesInDescendingOrder() async throws {
        let fixture = try TemporaryDirectory()
        for (index, name) in ["a", "b", "c", "d", "e", "f", "g"].enumerated() {
            try fixture.write("\(name).bin", bytes: (index + 1) * 10_000)
        }

        let result = try await DirectoryScanner(largestFileLimit: 3).scan(fixture.url)

        #expect(result.largestFiles.map(\.url.lastPathComponent) == ["g.bin", "f.bin", "e.bin"])
    }

    @Test func rejectsARootThatIsAFile() async throws {
        let fixture = try TemporaryDirectory()
        try fixture.write("file.bin", bytes: 1)

        await #expect(throws: ScanError.self) {
            try await DirectoryScanner().scan(fixture.url.appending(path: "file.bin"))
        }
    }

    @Test func throwsForAMissingRoot() async throws {
        let fixture = try TemporaryDirectory()

        await #expect(throws: (any Error).self) {
            try await DirectoryScanner().scan(fixture.url.appending(path: "missing", directoryHint: .isDirectory))
        }
    }

    @Test func throwsCancellationErrorWhenCancelled() async throws {
        let fixture = try TemporaryDirectory()
        try fixture.write("a.bin", bytes: 1)
        let root = fixture.url

        // The task cancels itself before scanning, so the outcome does not
        // depend on scheduling order.
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await DirectoryScanner().scan(root)
        }

        await #expect(throws: CancellationError.self) {
            try await task.value
        }
    }

    @Test func leavesTheScannedTreeUnchanged() async throws {
        let fixture = try TemporaryDirectory()
        try fixture.write("a.bin", bytes: 10_000)
        try fixture.write("sub/.hidden", bytes: 3_000)
        try fixture.write("sub/deeper/c.bin", bytes: 4_000)
        let before = try fixture.snapshot()

        _ = try await DirectoryScanner().scan(fixture.url)

        #expect(try fixture.snapshot() == before)
    }
}

/// A uniquely named directory under the system temporary directory, deleted on
/// deinit. Every helper takes paths relative to it.
final class TemporaryDirectory {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appending(path: "StorageCouncilTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        // Refuse to delete anything outside the temporary directory, whatever
        // `url` has become.
        let temporaryPath = FileManager.default.temporaryDirectory.path
        guard url.path.hasPrefix(temporaryPath), url.lastPathComponent.hasPrefix("StorageCouncilTests-") else {
            return
        }
        try? FileManager.default.removeItem(at: url)
    }

    func write(_ relativePath: String, bytes: Int) throws {
        let file = url.appending(path: relativePath)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: bytes).write(to: file)
    }

    func makeSparseFile(_ relativePath: String, logicalSize: UInt64) throws {
        let file = url.appending(path: relativePath)
        FileManager.default.createFile(atPath: file.path, contents: nil)
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: logicalSize)
        try handle.close()
    }

    func hardLink(_ existing: String, as newName: String) throws {
        let destination = url.appending(path: newName)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.linkItem(at: url.appending(path: existing), to: destination)
    }

    func symlink(_ name: String, pointingTo target: URL) throws {
        try FileManager.default.createSymbolicLink(at: url.appending(path: name), withDestinationURL: target)
    }

    func setPermissions(_ relativePath: String, _ mode: Int) throws {
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.appending(path: relativePath).path)
    }

    /// Relative path, size and modification date of every item, without following links.
    func snapshot() throws -> [String: String] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys) else {
            return [:]
        }
        var items: [String: String] = [:]
        for case let item as URL in enumerator {
            let values = try item.resourceValues(forKeys: Set(keys))
            let relative = String(item.path.dropFirst(url.path.count))
            items[relative] = "\(values.fileSize ?? -1)|\(values.contentModificationDate?.timeIntervalSince1970 ?? -1)"
        }
        return items
    }
}
