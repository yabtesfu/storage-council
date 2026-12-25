import Foundation
import Observation
import StorageCouncilAlerts
import StorageCouncilCore

/// The history of finished scans, kept as JSON by the alerts module's store.
@MainActor
@Observable
public final class HistoryModel {
    /// Oldest first.
    public private(set) var records: [ScanRecord] = []
    private(set) var loadFailure: String?
    /// Why the last finished scan was not saved. Kept apart from
    /// `loadFailure`, which the next load clears.
    private(set) var saveFailure: String?
    /// Where a damaged history file was copied before it was replaced.
    private(set) var damagedCopy: URL?
    private let store: ScanHistoryStore
    /// Counts loads, so an older load that finishes last cannot replace
    /// the records of a newer one.
    private var loads = 0

    public init(folder: URL) {
        store = ScanHistoryStore(folder: folder)
    }

    /// `~/Library/Application Support/Storage Council`.
    public static func production() -> HistoryModel {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return HistoryModel(folder: support.appending(path: "Storage Council", directoryHint: .isDirectory))
    }

    public var lastRecord: ScanRecord? { records.last }

    public func load() async {
        loads += 1
        let load = loads
        do {
            let loaded = try await store.load()
            guard load == loads else { return }
            records = loaded
            loadFailure = nil
        } catch {
            if load == loads { loadFailure = Self.describe(error) }
        }
    }

    /// Adds a finished scan, then reloads so expired records disappear.
    func record(_ result: ScanResult, date: Date = .now) async {
        do {
            if let copy = try await store.append(Self.record(from: result, date: date)) {
                damagedCopy = copy
            }
            saveFailure = nil
        } catch {
            saveFailure = Self.describe(error)
            return
        }
        await load()
    }

    static func record(from result: ScanResult, date: Date) -> ScanRecord {
        ScanRecord(
            date: date,
            totals: .init(fileCount: result.totalFileCount, logicalSize: result.totalLogicalSize, allocatedSize: result.totalAllocatedSize),
            categories: Dictionary(uniqueKeysWithValues: result.categories.map { category, total in
                (category.rawValue, ScanRecord.Totals(fileCount: total.fileCount, logicalSize: total.logicalSize, allocatedSize: total.allocatedSize))
            }))
    }

    /// Newest first, each with its change from the scan before it.
    var rows: [HistoryRow] {
        records.indices.reversed().map { index in
            HistoryRow(record: records[index], previous: index > 0 ? records[index - 1] : nil)
        }
    }

    private static func describe(_ error: any Error) -> String {
        switch error as? ScanHistoryError {
        case .damaged: "The history file could not be read."
        case .unsupportedVersion: "The history file was written by a newer version of Storage Council. It is left unchanged."
        case .notARegularFile: "Something other than a file is where the history file belongs. It is left unchanged."
        case nil: error.localizedDescription
        }
    }
}

struct HistoryRow: Identifiable {
    let record: ScanRecord
    let previous: ScanRecord?

    var id: Date { record.date }
    var size: Int64 { record.totals.allocatedSize }
    /// `nil` for the first scan.
    var change: Int64? { previous.map { record.totals.allocatedSize - $0.totals.allocatedSize } }

    /// Every category in either scan, largest change first. Categories this
    /// version does not know keep their stored name.
    var categoryChanges: [CategoryChange] {
        let keys = Set(record.categories.keys).union(previous.map { Array($0.categories.keys) } ?? [])
        return keys.map { key in
            CategoryChange(
                key: key,
                size: record.categories[key]?.allocatedSize ?? 0,
                change: previous.map { (record.categories[key]?.allocatedSize ?? 0) - ($0.categories[key]?.allocatedSize ?? 0) })
        }
        // Ties fall back to size, then name, so equal rows keep their places
        // between redraws.
        .sorted { lhs, rhs in
            let left = abs(lhs.change ?? lhs.size), right = abs(rhs.change ?? rhs.size)
            if left != right { return left > right }
            if lhs.size != rhs.size { return lhs.size > rhs.size }
            return lhs.key < rhs.key
        }
    }
}

struct CategoryChange: Identifiable {
    let key: String
    let size: Int64
    let change: Int64?

    var id: String { key }
    var title: String { FileCategory(rawValue: key)?.title ?? key }
}

/// A signed size such as "+4.2 GB" or "−1.1 GB", or "No change".
func formattedChange(_ bytes: Int64) -> String {
    if bytes == 0 { return "No change" }
    return (bytes > 0 ? "+" : "−") + formatted(Int64(clamping: bytes.magnitude))
}
