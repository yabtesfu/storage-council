import Foundation
import Testing
@testable import StorageCouncilCore

// Creating a million files takes minutes, so these run only on request:
//   STORAGE_COUNCIL_STRESS=1 swift test -c release --filter ScannerStressTests
@Suite(
    .enabled(if: ProcessInfo.processInfo.environment["STORAGE_COUNCIL_STRESS"] == "1", "set STORAGE_COUNCIL_STRESS=1 to run"),
    .serialized
)
struct ScannerStressTests {
    static let directories = 1_000
    static let filesPerDirectory = 1_000

    @Test(.timeLimit(.minutes(15)))
    func countsAMillionFilesExactly() async throws {
        let fixture = try TemporaryDirectory()
        try fixture.writeEmptyFiles(directories: Self.directories, filesEach: Self.filesPerDirectory)
        let expectedFiles = Self.directories * Self.filesPerDirectory
        let expectedDirectories = 1 + Self.directories

        let clock = ContinuousClock()
        let start = clock.now
        let result = try await DirectoryScanner().scan(fixture.url)
        print("Scanned \(result.totalFileCount) files in \(clock.now - start)")

        #expect(result.totalFileCount == expectedFiles)
        #expect(result.directories.count == expectedDirectories)
        #expect(result.issues.isEmpty)
    }

    @Test(.timeLimit(.minutes(15)))
    func stopsWithinHalfASecondOfCancellation() async throws {
        let fixture = try TemporaryDirectory()
        try fixture.writeEmptyFiles(directories: Self.directories, filesEach: Self.filesPerDirectory)
        let root = fixture.url

        let task = Task { try await DirectoryScanner().scan(root) }
        try await Task.sleep(for: .milliseconds(300))
        let clock = ContinuousClock()
        let cancelledAt = clock.now
        task.cancel()
        let outcome = await task.result
        let latency = clock.now - cancelledAt
        print("Cancellation took \(latency)")

        // A scan that finished before the cancel proves nothing about latency.
        guard case .failure(let error) = outcome, error is CancellationError else {
            Issue.record("The scan completed before it was cancelled; the tree is too small for this test")
            return
        }
        let limit = Duration.milliseconds(500)
        #expect(latency < limit)
    }
}

extension TemporaryDirectory {
    /// Creates empty files with POSIX calls: `FileManager` is noticeably
    /// slower at this volume, and empty files keep disk usage to metadata.
    func writeEmptyFiles(directories: Int, filesEach: Int) throws {
        for directory in 0..<directories {
            let folder = url.appending(path: "d\(directory)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for file in 0..<filesEach {
                let descriptor = folder.appending(path: "f\(file)").withUnsafeFileSystemRepresentation { path in
                    path.map { open($0, O_CREAT | O_WRONLY | O_EXCL, 0o644) } ?? -1
                }
                guard descriptor >= 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                close(descriptor)
            }
        }
    }
}
