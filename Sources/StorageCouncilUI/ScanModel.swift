import Foundation
import Observation
import StorageCouncilCore
import SwiftUI

/// The window's state: the volume's capacity and the latest scan.
@MainActor
@Observable
public final class ScanModel {
    public enum Phase: Equatable {
        case idle
        case scanning
        case finished
        case cancelled
        case failed(String)
    }

    public private(set) var phase: Phase = .idle
    /// The latest report of a running scan; `nil` before the first report.
    public private(set) var progress: ScanProgress?
    /// The last completed scan. A cancelled or failed scan leaves the previous
    /// result in place.
    public private(set) var result: ScanResult?
    public private(set) var capacity: VolumeCapacity?
    public private(set) var capacityError: String?
    public var selectedCategory: FileCategory? {
        didSet {
            guard selectedCategory != oldValue else { return }
            selectedItems = []
            listItems()
        }
    }
    /// Rows selected in the detail table, by URL. Cleared when the category changes.
    public var selectedItems: Set<URL> = []
    /// The detail table's sort order, kept across categories and rescans. It
    /// reorders the listed items only, which are always the largest ones.
    var itemSortOrder = [KeyPathComparator(\ItemRow.size, order: .reverse)] {
        didSet { if itemSortOrder != oldValue { itemRows = ItemRow.sorted(listedRows, by: itemSortOrder) } }
    }
    /// Which of the detail table's columns show, kept like the sort order.
    /// Hiding the sorted column sorts by size again: rows in the order of a
    /// column that is not there look unsorted.
    var itemColumns = TableColumnCustomization<ItemRow>() {
        didSet {
            guard let key = itemSortOrder.first?.keyPath else { return }
            let isHidden = key == \ItemRow.location && itemColumns[visibility: "folder"] != .visible
                || key == \ItemRow.riskRank && itemColumns[visibility: "risk"] == .hidden
            if isHidden { itemSortOrder = [KeyPathComparator(\ItemRow.size, order: .reverse)] }
        }
    }
    /// The selected category's listed items in table order. Sorted when the
    /// category, the order or the result changes, not each time the table
    /// redraws, which happens on every selection change.
    private(set) var itemRows: [ItemRow] = []
    /// The same rows in the scanner's order, built once per category and
    /// result so that a new sort order only sorts.
    private var listedRows: [ItemRow] = []
    /// Whether the lists include macOS's own files.
    public var showsSystemItems = false {
        didSet {
            guard showsSystemItems != oldValue else { return }
            listItems()
            selectedItems.formIntersection(itemRows.map(\.id))
        }
    }
    /// macOS's own files among the selected category's largest items,
    /// counted whether they are shown or not.
    private(set) var systemItemCount = 0
    /// Sizes of the listed rows by the risk the advisor shows.
    private(set) var riskSummary = RiskSummary()
    /// `nil` when the app offers no advice; the table then has no risk column.
    public let advisor: AdvisorModel?
    /// `nil` when the app offers no cleanup.
    public let cleanup: CleanupModel?
    /// Receives each finished scan; `nil` keeps no history.
    public let history: HistoryModel?
    /// Scan URLs of items moved to the Trash since the result was scanned.
    /// Their rows, and rows inside them, are hidden until a scan that
    /// started after the move replaces the result.
    private(set) var movedItems: [URL] = [] {
        didSet { movedComponents = movedItems.map(\.standardComponents) }
    }
    private var movedComponents: [[String]] = []
    /// `movedItems.count` when the running scan started.
    private var movesBeforeScan = 0

    public let root: URL
    private let scanner: DirectoryScanner
    private let systemItems: SystemItemCheck
    private(set) var scanTask: Task<Void, Never>?
    /// Saving the last finished scan to the history, kept for tests.
    private(set) var historyTask: Task<Void, Never>?
    /// Counts capacity reads, so that a slower, older read cannot overwrite
    /// a newer one.
    private var capacityReads = 0

    /// The default root is the Data volume, which holds every user file. A
    /// scan of `/` would reach the same files through firmlinks.
    public init(
        root: URL = URL(fileURLWithPath: "/System/Volumes/Data", isDirectory: true),
        scanner: DirectoryScanner = DirectoryScanner(),
        advisor: AdvisorModel? = nil,
        cleanup: CleanupModel? = nil,
        history: HistoryModel? = nil,
        systemItems: SystemItemCheck = .none
    ) {
        self.root = root
        self.scanner = scanner
        self.systemItems = systemItems
        self.advisor = advisor
        self.cleanup = cleanup
        self.history = history
        advisor?.onAdviceChange = { [weak self] in self?.listItems() }
        cleanup?.onMoved = { [weak self] in self?.hideMoved($0) }
    }

    public var isScanning: Bool { phase == .scanning }

    /// Categories of the last result, largest first, with Other last because
    /// it holds what the rules could not sort. Empty categories are left out.
    public var categoryRows: [CategoryRow] {
        result.map(CategoryRow.rows(for:)) ?? []
    }

    /// Unmeasured items of the last result, grouped by what the user can do
    /// about them.
    public var unmeasured: UnmeasuredCounts {
        UnmeasuredCounts(result?.issues ?? [])
    }

    public func refreshCapacity() async {
        capacityReads += 1
        let read = capacityReads
        let outcome: Result<VolumeCapacity, any Error>
        do {
            outcome = .success(try await Self.readCapacity(containing: root))
        } catch {
            outcome = .failure(error)
        }
        guard read == capacityReads else { return }
        switch outcome {
        case .success(let value):
            capacity = value
            capacityError = nil
        case .failure(let error):
            capacityError = error.localizedDescription
        }
    }

    /// Runs off the main actor: the space available for important use comes
    /// from a system service, and the call waits for its answer.
    @concurrent
    private nonisolated static func readCapacity(containing url: URL) async throws -> VolumeCapacity {
        try VolumeCapacity.read(containing: url)
    }

    /// Starts a scan unless one is running.
    public func startScan() {
        guard !isScanning else { return }
        // Set before the task runs, so a second call in the same main actor
        // turn sees the scan and cannot start another one.
        phase = .scanning
        scanTask = Task { await scan() }
    }

    public func cancelScan() {
        scanTask?.cancel()
    }

    /// Runs one scan to completion, cancellation or failure. Callers outside
    /// tests go through `startScan`, which prevents overlapping scans.
    func scan() async {
        phase = .scanning
        progress = nil
        movesBeforeScan = movedItems.count
        // Not awaited, so the scan starts without waiting for the capacity
        // service. The read counter discards it if the closing read wins.
        Task { await refreshCapacity() }

        // Progress arrives on the scanner's executor. Only the newest report
        // matters, so older ones are dropped while the main actor is busy.
        let (reports, continuation) = AsyncStream.makeStream(of: ScanProgress.self, bufferingPolicy: .bufferingNewest(1))
        let progressUpdates = Task {
            for await report in reports {
                progress = report
            }
        }

        let outcome: Result<ScanResult, any Error>
        do {
            outcome = .success(try await scanner.scan(root) { continuation.yield($0) })
        } catch {
            outcome = .failure(error)
        }
        // Drain the stream on every path, so no report from this scan can
        // land after its phase changes or after the next scan starts.
        continuation.finish()
        await progressUpdates.value

        switch outcome {
        case .success(let scanned):
            replaceResult(with: scanned)
            historyTask = history.map { history in Task { await history.record(scanned) } }
            let previousCategory = selectedCategory
            // Keep the selection across scans while that category still has files.
            if selectedCategory.flatMap({ scanned.categories[$0] }) == nil {
                selectedCategory = CategoryRow.rows(for: scanned).first?.category
            }
            // Drop selected rows the new result no longer lists, so Show in
            // Finder never receives a path that is gone.
            // A changed category was already listed by its didSet.
            if selectedCategory == previousCategory { listItems() }
            selectedItems.formIntersection(itemRows.map(\.id))
            phase = .finished
        case .failure(is CancellationError):
            phase = .cancelled
        case .failure(let error):
            phase = .failed(error.localizedDescription)
        }
        await refreshCapacity()
    }

    /// Frees the previous result off the main actor. Its directory tree can
    /// hold hundreds of thousands of nodes, and freeing them here blocked the
    /// window at the end of a scan. If the task finishes before this function
    /// returns, the main actor frees the result as before.
    private func replaceResult(with scanned: ScanResult) {
        let previous = result
        result = scanned
        // Moves made during the scan may not be in its result.
        movedItems.removeFirst(min(movesBeforeScan, movedItems.count))
        advisor?.resultReplaced()
        Task.detached(priority: .utility) { withExtendedLifetime(previous) {} }
    }

    /// Opens the cleanup confirmation for these rows, in table order.
    func startCleanup(_ urls: Set<URL>) {
        guard let cleanup, !isScanning else { return }
        cleanup.begin(itemRows.filter { urls.contains($0.id) }.map(\.cleanupCandidate))
    }

    private func hideMoved(_ urls: [URL]) {
        movedItems += urls
        // Rows inside a moved folder are hidden too, so they leave the selection.
        selectedItems = selectedItems.filter { !isMoved($0) }
        listItems()
        // Moving to the Trash frees nothing until the Trash is emptied, so
        // the reading usually stays the same; it is read again regardless.
        Task { await refreshCapacity() }
    }

    private func isMoved(_ url: URL) -> Bool {
        guard !movedComponents.isEmpty else { return false }
        let item = url.standardComponents
        return movedComponents.contains { components(item, areWithin: $0, strictly: false) }
    }

    /// A category's largest items that are still in place.
    private func currentItems(in category: FileCategory) -> [CategoryItem] {
        let items = result?.largestItems[category] ?? []
        return movedItems.isEmpty ? items : items.filter { !isMoved($0.url) }
    }

    /// The largest items of every category, without macOS's own files, for
    /// one analysis. A folder listed in several categories is included once,
    /// under the category that holds most of it.
    var analysisSubjects: [AdviceSubject] {
        var subjects: [URL: AdviceSubject] = [:]
        for row in categoryRows {
            for item in currentItems(in: row.category) where !systemItems.isSystemItem(item.url) {
                let subject = ItemRow.subject(for: item, categoryName: row.category.title)
                if let known = subjects[item.url], known.sizeBytes >= subject.sizeBytes { continue }
                subjects[item.url] = subject
            }
        }
        return subjects.values.sorted { ($0.sizeBytes, $1.url.path) > ($1.sizeBytes, $0.url.path) }
    }

    private func listItems() {
        var items = selectedCategory.map(currentItems) ?? []
        let isSystemItem = items.map { systemItems.isSystemItem($0.url) }
        systemItemCount = isSystemItem.count { $0 }
        if !showsSystemItems { items = zip(items, isSystemItem).filter { !$1 }.map(\.0) }
        if let advisor, let category = selectedCategory {
            advisor.checkBuiltIn(items.map { ItemRow.subject(for: $0, categoryName: category.title) })
        }
        listedRows = items.map { ItemRow($0, advice: advisor?.advice[$0.url]) }
        itemRows = ItemRow.sorted(listedRows, by: itemSortOrder)
        var summary = RiskSummary()
        for row in listedRows {
            if let risk = row.risk {
                summary.bytes[risk, default: 0] += row.size
            } else {
                summary.notJudged += row.size
            }
        }
        riskSummary = summary
    }
}

/// Items a scan could not measure, grouped by what the user can do about them.
public struct UnmeasuredCounts: Equatable, Sendable {
    /// Items macOS refused to read (`EPERM`): privacy settings, which Full
    /// Disk Access lifts, or System Integrity Protection, which Full Disk
    /// Access does not lift. The error does not say which.
    public var protectedByMacOS = 0
    /// Items denied by Unix permissions, that vanished, or that failed to read.
    public var unreadable = 0
    /// Cloud placeholder folders, skipped because listing them would download them.
    public var cloudOnly = 0

    init(protectedByMacOS: Int, unreadable: Int, cloudOnly: Int) {
        self.protectedByMacOS = protectedByMacOS
        self.unreadable = unreadable
        self.cloudOnly = cloudOnly
    }

    public init(_ issues: [ScanIssue]) {
        for issue in issues {
            switch issue.kind {
            case .notPermitted: protectedByMacOS += 1
            case .skippedDataless: cloudOnly += 1
            case .accessDenied, .vanished, .other: unreadable += 1
            }
        }
    }

    public var total: Int { protectedByMacOS + unreadable + cloudOnly }
    public var isEmpty: Bool { total == 0 }
}

public enum FullDiskAccess {
    /// The Full Disk Access list in System Settings > Privacy & Security.
    /// Opening it changes nothing; the user turns access on there. Apple
    /// documents no URL for this pane: the string relies on the legacy pane ID
    /// and the `Privacy_AllFiles` anchor, which System Settings declares in
    /// SecurityPrivacyExtension.appex (verified on macOS 27.3). Check them
    /// there after an OS update.
    public static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!
}

/// One line of the detail table. The sort keys are stored, not computed,
/// because a sort reads them many times per row.
struct ItemRow: Identifiable {
    let item: CategoryItem
    let name: String
    /// The parent folder, with the home folder written as `~`.
    let location: String
    let size: Int64
    /// The risk the advisor shows, if any.
    let risk: AdviceRisk?
    /// 0 for high, then medium, low impact, and rows without a verdict last,
    /// so the column's first click, which sorts ascending, puts high first.
    let riskRank: Int
    /// What the item is, in a few words, if anything is known.
    let what: String?
    // Bridged once here: comparing Swift strings with
    // `localizedStandardCompare` bridges both sides on every comparison,
    // which made a sort of 100,000 names about seven times slower.
    private let nameKey: NSString
    private let locationKey: NSString

    var id: URL { item.url }

    init(_ item: CategoryItem) {
        self.init(item, risk: nil)
    }

    init(_ item: CategoryItem, advice: ItemAdvice?) {
        self.init(item, risk: advice?.shown?.risk, what: advice?.what)
    }

    init(_ item: CategoryItem, risk: AdviceRisk?, what: String? = nil) {
        self.what = what
        self.item = item
        name = item.url.lastPathComponent
        location = (item.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
        size = item.size.allocatedSize
        self.risk = risk
        riskRank = risk.map { AdviceRisk.high.rawValue - $0.rawValue } ?? AdviceRisk.allCases.count
        nameKey = NSString(string: name)
        locationKey = NSString(string: location)
    }

    static func sorted(_ rows: [ItemRow], by order: [KeyPathComparator<ItemRow>]) -> [ItemRow] {
        let comparisons = order.map(comparison(for:))
        // Sorts positions, then gathers the rows once: moving whole rows,
        // each with several references, during the sort cost more than
        // sorting integer positions.
        let positions = rows.indices.sorted { lhs, rhs in
            for compare in comparisons {
                let result = compare(rows[lhs], rows[rhs])
                if result != .orderedSame { return result == .orderedAscending }
            }
            return false
        }
        return positions.map { rows[$0] }
    }

    private static func comparison(for comparator: KeyPathComparator<ItemRow>) -> (ItemRow, ItemRow) -> ComparisonResult {
        guard let forward = directComparison(for: comparator) else { return comparator.compare }
        return comparator.order == .forward ? forward : { forward($1, $0) }
    }

    /// The forward comparison for one of the table's own comparators, or
    /// `nil` for any other, which then sorts with its own `compare`.
    /// `KeyPathComparator.compare` reads values through type-erased key
    /// paths and comparators, and even matching its key path on each
    /// comparison is slow: either made a sort of 100,000 rows take seconds,
    /// so the choice is made once per sort. The references match what
    /// `TableColumn(_:value:)` creates: names and folders with
    /// `String.StandardComparator.localizedStandard`, which sorts as Finder
    /// does. A bare `.localizedStandard` in this position resolves to
    /// `String.Comparator` instead, a different type that never compares
    /// equal. The inner comparator is not public, so equality with a
    /// reference comparator is what identifies it.
    static func directComparison(for comparator: KeyPathComparator<ItemRow>) -> ((ItemRow, ItemRow) -> ComparisonResult)? {
        let order = comparator.order
        if comparator == KeyPathComparator(\ItemRow.size, order: order) {
            return { $0.size < $1.size ? .orderedAscending : $0.size > $1.size ? .orderedDescending : .orderedSame }
        }
        if comparator == KeyPathComparator(\ItemRow.riskRank, order: order) {
            return { $0.riskRank < $1.riskRank ? .orderedAscending : $0.riskRank > $1.riskRank ? .orderedDescending : .orderedSame }
        }
        if comparator == KeyPathComparator(\ItemRow.name, comparator: String.StandardComparator.localizedStandard, order: order) {
            return { $0.nameKey.localizedStandardCompare($1.nameKey as String) }
        }
        if comparator == KeyPathComparator(\ItemRow.location, comparator: String.StandardComparator.localizedStandard, order: order) {
            return { $0.locationKey.localizedStandardCompare($1.locationKey as String) }
        }
        return nil
    }

    var cleanupCandidate: CleanupCandidate {
        CleanupCandidate(url: item.url, name: name, location: location)
    }

    static func subject(for item: CategoryItem, categoryName: String) -> AdviceSubject {
        AdviceSubject(url: item.url, isFolder: item.kind == .folder, sizeBytes: item.size.allocatedSize, categoryName: categoryName)
    }
}

/// One category's line in the sidebar.
public struct CategoryRow: Identifiable, Equatable, Sendable {
    public let category: FileCategory
    public let size: SizeTotal
    /// Share of the scanned total on disk, from 0 to 1.
    public let share: Double

    public var id: FileCategory { category }

    public static func rows(for result: ScanResult) -> [CategoryRow] {
        let total = Double(max(result.totalAllocatedSize, 1))
        return result.categories
            .filter { $0.value.fileCount > 0 }
            .sorted { lhs, rhs in
                if (lhs.key == .other) != (rhs.key == .other) { return rhs.key == .other }
                if lhs.value.allocatedSize != rhs.value.allocatedSize { return lhs.value.allocatedSize > rhs.value.allocatedSize }
                return lhs.key.title < rhs.key.title
            }
            .map { CategoryRow(category: $0.key, size: $0.value, share: Double($0.value.allocatedSize) / total) }
    }
}
