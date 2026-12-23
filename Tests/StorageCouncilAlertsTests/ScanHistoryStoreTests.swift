import Foundation
import Testing
@testable import StorageCouncilAlerts

private let day: TimeInterval = 86_400
private let start = Date(timeIntervalSinceReferenceDate: 800_000_000.25)

private func record(daysAfterStart days: Double, size: Int64 = 100) -> ScanRecord {
    let totals = ScanRecord.Totals(fileCount: 2, logicalSize: size, allocatedSize: size + 1)
    return ScanRecord(date: start + days * day, totals: totals, categories: ["videos": totals])
}

/// A fresh temporary folder, removed afterwards. Removal is refused for
/// anything that does not resolve to a location inside the temporary directory.
private func withTemporaryFolder(_ body: (URL) async throws -> Void) async throws {
    let manager = FileManager.default
    let folder = manager.temporaryDirectory.appending(path: "alerts-\(UUID().uuidString)")
    try manager.createDirectory(at: folder, withIntermediateDirectories: false)
    defer {
        let root = manager.temporaryDirectory.resolvingSymlinksInPath().pathComponents
        let target = folder.resolvingSymlinksInPath().pathComponents
        if target.count > root.count, Array(target.prefix(root.count)) == root {
            do {
                try manager.removeItem(at: folder)
            } catch {
                Issue.record(error, "Could not remove the temporary folder")
            }
        } else {
            Issue.record("Refused to remove a folder outside the temporary directory")
        }
    }
    try await body(folder)
}

private func names(in folder: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
}

@Suite struct ScanHistoryStoreTests {
    @Test func missingFileIsAnEmptyHistory() async throws {
        try await withTemporaryFolder { folder in
            let value1 = try await ScanHistoryStore(folder: folder).load()
            #expect(value1 == [])
            let value2 = try names(in: folder)
            #expect(value2 == [])
        }
    }

    @Test func createsTheFolderOnFirstAppend() async throws {
        try await withTemporaryFolder { folder in
            let nested = folder.appending(path: "a/b")
            try await ScanHistoryStore(folder: nested).append(record(daysAfterStart: 0))
            let value3 = try names(in: nested)
            #expect(value3 == ["scan-history.json"])
        }
    }

    @Test func roundTripsInDateOrder() async throws {
        try await withTemporaryFolder { folder in
            let store = ScanHistoryStore(folder: folder)
            try await store.append(record(daysAfterStart: 2, size: 2))
            try await store.append(record(daysAfterStart: 1, size: 1))
            let loaded = try await ScanHistoryStore(folder: folder).load()
            #expect(loaded == [record(daysAfterStart: 1, size: 1), record(daysAfterStart: 2, size: 2)])
        }
    }

    @Test func dropsRecordsOlderThanOneYear() async throws {
        try await withTemporaryFolder { folder in
            let store = ScanHistoryStore(folder: folder)
            try await store.append(record(daysAfterStart: 0))
            try await store.append(record(daysAfterStart: 1))
            try await store.append(record(daysAfterStart: 366))
            let value4 = try await store.load()
            #expect(value4 == [record(daysAfterStart: 1), record(daysAfterStart: 366)])
        }
    }

    @Test func anOlderRecordExpiresNothingAndIsKept() async throws {
        try await withTemporaryFolder { folder in
            let store = ScanHistoryStore(folder: folder)
            try await store.append(record(daysAfterStart: 1000))
            try await store.append(record(daysAfterStart: 0))
            let kept = try await store.load()
            #expect(kept == [record(daysAfterStart: 0), record(daysAfterStart: 1000)])
        }
    }

    @Test func oneScanWithAFutureClockErasesNothing() async throws {
        try await withTemporaryFolder { folder in
            let store = ScanHistoryStore(folder: folder)
            for days in [0.0, 1, 5000, 2] {
                try await store.append(record(daysAfterStart: days))
            }
            let kept = try await store.load()
            #expect(kept == [0.0, 1, 2, 5000].map { record(daysAfterStart: $0) })
        }
    }

    @Test func expiredRecordsGoOnTheScanAfterALongGap() async throws {
        try await withTemporaryFolder { folder in
            let store = ScanHistoryStore(folder: folder)
            try await store.append(record(daysAfterStart: 0))
            try await store.append(record(daysAfterStart: 500))
            let afterGap = try await store.load()
            #expect(afterGap == [record(daysAfterStart: 0), record(daysAfterStart: 500)])

            try await store.append(record(daysAfterStart: 501))
            let afterNext = try await store.load()
            #expect(afterNext == [record(daysAfterStart: 500), record(daysAfterStart: 501)])
        }
    }

    @Test func aRecordThatCannotBeSavedLeavesADamagedFileAlone() async throws {
        try await withTemporaryFolder { folder in
            let file = folder.appending(path: "scan-history.json")
            try Data("not json".utf8).write(to: file)

            await #expect(throws: EncodingError.self) {
                try await ScanHistoryStore(folder: folder).append(record(daysAfterStart: .infinity))
            }
            let remaining = try names(in: folder)
            #expect(remaining == ["scan-history.json"])
        }
    }

    @Test func aFailedWriteLeavesTheDamagedFileInPlace() async throws {
        try await withTemporaryFolder { folder in
            let manager = FileManager.default
            let file = folder.appending(path: "scan-history.json")
            let contents = Data("not json".utf8)
            try contents.write(to: file)
            // An immutable file can be copied but not replaced. The copy
            // inherits the flag, which is cleared so the folder can be removed.
            try manager.setAttributes([.immutable: true], ofItemAtPath: file.path)
            defer {
                for name in (try? names(in: folder)) ?? [] {
                    try? manager.setAttributes(
                        [.immutable: false], ofItemAtPath: folder.appending(path: name).path)
                }
            }

            await #expect(throws: (any Error).self) {
                try await ScanHistoryStore(folder: folder).append(record(daysAfterStart: 0))
            }
            let remaining = try Data(contentsOf: file)
            #expect(remaining == contents)
            let entries = try names(in: folder)
            #expect(entries.count == 2, "the original and the copy made before the write")
        }
    }

    @Test func versionZeroIsDamaged() async throws {
        try await withTemporaryFolder { folder in
            let file = folder.appending(path: "scan-history.json")
            try Data(#"{"version":0,"records":[]}"#.utf8).write(to: file)

            await #expect(throws: ScanHistoryError.damaged) {
                try await ScanHistoryStore(folder: folder).load()
            }
        }
    }

    @Test(arguments: ["", "not json", #"{"version":1,"records":[{"date":1}]}"#])
    func damagedFileIsReportedAndKept(contents: String) async throws {
        try await withTemporaryFolder { folder in
            let file = folder.appending(path: "scan-history.json")
            try Data(contents.utf8).write(to: file)
            let store = ScanHistoryStore(folder: folder)

            await #expect(throws: ScanHistoryError.damaged) { try await store.load() }
            let value6 = try Data(contentsOf: file)
            #expect(value6 == Data(contents.utf8))

            let setAside = try #require(try await store.append(record(daysAfterStart: 0)))
            let value7 = try Data(contentsOf: setAside)
            #expect(value7 == Data(contents.utf8))
            #expect(setAside.deletingLastPathComponent().lastPathComponent == folder.lastPathComponent)
            let value8 = try await store.load()
            #expect(value8 == [record(daysAfterStart: 0)])
        }
    }

    @Test func newerFormatIsLeftUntouched() async throws {
        try await withTemporaryFolder { folder in
            let file = folder.appending(path: "scan-history.json")
            let contents = Data(#"{"version":2,"something":"else"}"#.utf8)
            try contents.write(to: file)
            let store = ScanHistoryStore(folder: folder)

            let expected = ScanHistoryError.unsupportedVersion(2)
            await #expect(throws: expected) { try await store.load() }
            await #expect(throws: expected) { try await store.append(record(daysAfterStart: 0)) }
            let value9 = try Data(contentsOf: file)
            #expect(value9 == contents)
            let value10 = try names(in: folder)
            #expect(value10 == ["scan-history.json"])
        }
    }

    @Test func symbolicLinkIsRefused() async throws {
        try await withTemporaryFolder { folder in
            let inside = folder.appending(path: "store")
            try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: false)
            let outside = folder.appending(path: "outside.json")
            let contents = Data("keep".utf8)
            try contents.write(to: outside)
            let link = inside.appending(path: "scan-history.json")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
            let store = ScanHistoryStore(folder: inside)

            await #expect(throws: ScanHistoryError.notARegularFile) { try await store.load() }
            await #expect(throws: ScanHistoryError.notARegularFile) {
                try await store.append(record(daysAfterStart: 0))
            }
            let value11 = try Data(contentsOf: outside)
            #expect(value11 == contents)
            let value12 = try names(in: inside)
            #expect(value12 == ["scan-history.json"])
        }
    }

    @Test func unreadableFileIsNotReplaced() async throws {
        try await withTemporaryFolder { folder in
            let store = ScanHistoryStore(folder: folder)
            try await store.append(record(daysAfterStart: 0))
            let file = folder.appending(path: "scan-history.json")
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)

            await #expect(throws: (any Error).self) { try await store.append(record(daysAfterStart: 1)) }

            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            let value13 = try await store.load()
            #expect(value13 == [record(daysAfterStart: 0)])
            let value14 = try names(in: folder)
            #expect(value14 == ["scan-history.json"])
        }
    }
}
