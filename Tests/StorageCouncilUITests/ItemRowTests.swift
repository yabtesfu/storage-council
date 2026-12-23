import Foundation
import Testing
@testable import StorageCouncilCore
@testable import StorageCouncilUI

@MainActor
@Suite struct ItemRowTests {
    private let items = [
        item("/data/b/file10.mp4", bytes: 300),
        item("/data/c/File9.mp4", bytes: 200),
        item("/data/a/clip.mp4", bytes: 100),
    ]

    @Test func startsLargestFirst() {
        let rows = ItemRow.sorted(items.reversed().map(ItemRow.init), by: ScanModel().itemSortOrder)

        #expect(rows.map(\.size) == [300, 200, 100])
    }

    @Test func sortsNamesTheWayFinderDoes() {
        let rows = ItemRow.sorted(items.map(ItemRow.init), by: [KeyPathComparator(\ItemRow.name, comparator: String.StandardComparator.localizedStandard)])

        // Case is ignored and 9 comes before 10.
        #expect(rows.map(\.name) == ["clip.mp4", "File9.mp4", "file10.mp4"])
    }

    @Test func sortsByLocation() {
        let rows = ItemRow.sorted(items.map(ItemRow.init), by: [KeyPathComparator(\ItemRow.location, comparator: String.StandardComparator.localizedStandard)])

        #expect(rows.map(\.location) == ["/data/a", "/data/b", "/data/c"])
    }

    @Test func sortsSmallestFirstWhenReversed() {
        let rows = ItemRow.sorted(items.map(ItemRow.init), by: [KeyPathComparator(\ItemRow.size)])

        #expect(rows.map(\.size) == [100, 200, 300])
    }

    /// The fast comparisons must order rows exactly as the table's own
    /// comparators would, including ties broken by a second column.
    @Test(arguments: [SortOrder.forward, .reverse])
    func sortsInTheSameOrderAsKeyPathComparator(order: SortOrder) {
        let names = ["b", "B", "a10", "a9", "a 1", "é", "e", "Z", "_x", "-y", "file (2).txt", "file.txt", "ß", "日本", "١٢", ".hidden"]
        let items = names.enumerated().map { index, name in
            Self.item("/data/\(names[(index + 3) % names.count])/\(name)", bytes: Int64(index % 4))
        }
        let risks: [AdviceRisk?] = [nil, .low, .medium, .high]
        let unsorted = items.enumerated().map { index, item in ItemRow(item, risk: risks[index % risks.count]) }
        let orders: [[KeyPathComparator<ItemRow>]] = [
            [KeyPathComparator(\.name, comparator: String.StandardComparator.localizedStandard, order: order)],
            [KeyPathComparator(\.location, comparator: String.StandardComparator.localizedStandard, order: order)],
            [KeyPathComparator(\.size, order: order)],
            [KeyPathComparator(\.riskRank, order: order), KeyPathComparator(\.size, order: .reverse)],
            [KeyPathComparator(\.size, order: order), KeyPathComparator(\.name, comparator: String.StandardComparator.localizedStandard, order: .reverse)],
            // Not one of the table's comparators: sorted by its own comparison.
            [KeyPathComparator(\.name, comparator: String.StandardComparator.lexical, order: order)],
        ]

        for comparators in orders {
            #expect(ItemRow.sorted(unsorted, by: comparators).map(\.id) == unsorted.sorted(using: comparators).map(\.id))
        }
    }

    /// The table's own comparators take the fast path; any other string
    /// comparator falls back to its own comparison.
    @Test(arguments: [SortOrder.forward, .reverse])
    func comparesDirectlyOnlyForTheTablesComparators(order: SortOrder) {
        #expect(ItemRow.directComparison(for: KeyPathComparator(\.size, order: order)) != nil)
        #expect(ItemRow.directComparison(for: KeyPathComparator(\.riskRank, order: order)) != nil)
        #expect(ItemRow.directComparison(for: KeyPathComparator(\.name, comparator: String.StandardComparator.localizedStandard, order: order)) != nil)
        #expect(ItemRow.directComparison(for: KeyPathComparator(\.location, comparator: String.StandardComparator.localizedStandard, order: order)) != nil)
        #expect(ItemRow.directComparison(for: KeyPathComparator(\.name, comparator: String.StandardComparator.lexical, order: order)) == nil)
        #expect(ItemRow.directComparison(for: KeyPathComparator(\.location, comparator: String.StandardComparator.localized, order: order)) == nil)
    }

    /// Records how long building and sorting rows take, at the app's limit
    /// of 100 rows per category and far past it, so the limit can be raised
    /// with a known cost. At 100 rows a sort must take under 50 ms. Run with
    /// `STORAGE_COUNCIL_SORT_TIMING=1 swift test -c release --filter recordsSortTime`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["STORAGE_COUNCIL_SORT_TIMING"] != nil),
          arguments: [100, 100_000])
    func recordsSortTime(rowCount: Int) {
        let items = (0..<rowCount).map { index in
            // 7,919 shares no factor with either count, so this visits every index once, out of order.
            let scrambled = (index * 7_919) % rowCount
            return Self.item("/Users/test/folder\(scrambled % 500)/file\(scrambled).mp4", bytes: Int64(scrambled))
        }
        let orders: [(String, KeyPathComparator<ItemRow>)] = [
            ("name", KeyPathComparator(\.name, comparator: String.StandardComparator.localizedStandard)),
            ("size", KeyPathComparator(\.size, order: .reverse)),
            ("location", KeyPathComparator(\.location, comparator: String.StandardComparator.localizedStandard)),
        ]

        let clock = ContinuousClock()
        var rows: [ItemRow] = []
        // Runs when a scan finishes or the category changes.
        let building = clock.measure { rows = items.map(ItemRow.init) }
        print("Building \(rowCount.formatted()) rows: \(building)")

        // Runs when the user clicks a column.
        for (column, order) in orders {
            var sorted: [ItemRow] = []
            let time = clock.measure { sorted = ItemRow.sorted(rows, by: [order]) }
            print("Sorting \(rowCount.formatted()) rows by \(column): \(time)")
            #expect(sorted.count == rowCount)
            // The target set for the lists the app shows today.
            if rowCount <= 100 {
                #expect(time < .milliseconds(50))
            }
        }
    }

    private static func item(_ path: String, bytes: Int64) -> CategoryItem {
        var size = SizeTotal()
        size.add(logical: bytes, allocated: bytes)
        return CategoryItem(url: URL(fileURLWithPath: path), kind: .file, size: size)
    }
}
