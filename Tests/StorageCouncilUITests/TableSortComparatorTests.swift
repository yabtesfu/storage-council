import AppKit
import Foundation
import SwiftUI
import Testing
@testable import StorageCouncilCore
@testable import StorageCouncilUI

/// Sorts the app's real detail table through AppKit, as a click on a column
/// header does, and checks that every comparator SwiftUI writes to the sort
/// order takes the fast path. Comparators built by hand in other tests can
/// differ in type from the ones the table creates. Needs a logged-in window
/// server, as `swift test` on this Mac has.
@MainActor
@Suite struct TableSortComparatorTests {
    /// Without an advisor the table has no risk column.
    @Test(arguments: [false, true])
    func everyColumnSortTakesTheFastPath(withAdvisor: Bool) throws {
        let items = [
            Self.item("/data/b/two.mp4", bytes: 200),
            Self.item("/data/a/one.mp4", bytes: 100),
        ]
        var result = ScanResult(root: URL(fileURLWithPath: "/data"))
        result.largestItems[.videos] = items
        let recorder = SortOrderRecorder()

        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        // Swift owns the window; closing must not release it a second time.
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let detail = CategoryDetail(
            category: .videos,
            result: result,
            rows: items.map(ItemRow.init),
            selection: .constant([]),
            sortOrder: Binding(get: { recorder.order }, set: { recorder.record($0) }),
            advisor: withAdvisor
                ? AdvisorModel(engine: FakeAdviceEngine(), keyStore: FakeKeyStore(), preferencesStore: InMemoryPreferences())
                : nil
        )
        let host = NSHostingView(rootView: detail.frame(width: 700, height: 400))
        window.contentView = host
        // SwiftUI creates the table during layout, and each sort descriptor
        // change writes to the binding synchronously, so nothing waits.
        host.layoutSubtreeIfNeeded()
        let table = try #require(Self.tableView(in: host))

        var sorted = 0
        // "What It Is" is free text, so it alone has no order.
        let unsorted = table.tableColumns.filter { $0.sortDescriptorPrototype == nil }.map(\.title)
        #expect(unsorted == (withAdvisor ? ["What It Is"] : []))
        for column in table.tableColumns {
            guard let prototype = column.sortDescriptorPrototype else { continue }
            let reversed = try #require(prototype.reversedSortDescriptor as? NSSortDescriptor)
            for descriptor in [prototype, reversed] {
                table.sortDescriptors = [descriptor]
                sorted += 1
            }
        }

        let columns: [PartialKeyPath<ItemRow>] = withAdvisor
            ? [\ItemRow.riskRank, \ItemRow.size, \ItemRow.name, \ItemRow.location]
            : [\ItemRow.size, \ItemRow.name, \ItemRow.location]
        #expect(sorted == columns.count * 2)
        #expect(!recorder.writes.isEmpty)
        for order in recorder.writes {
            for comparator in order {
                #expect(ItemRow.directComparison(for: comparator) != nil, "Slow path for \(comparator)")
            }
        }
        // Both directions of every column reached the binding.
        let firsts = recorder.writes.compactMap(\.first)
        for column in columns {
            #expect(Set(firsts.filter { $0.keyPath == column }.map { $0.order == .forward }) == [true, false])
        }
    }

    private static func tableView(in view: NSView) -> NSTableView? {
        if let table = view as? NSTableView { return table }
        for subview in view.subviews {
            if let table = tableView(in: subview) { return table }
        }
        return nil
    }

    private static func item(_ path: String, bytes: Int64) -> CategoryItem {
        var size = SizeTotal()
        size.add(logical: bytes, allocated: bytes)
        return CategoryItem(url: URL(fileURLWithPath: path), kind: .file, size: size)
    }
}

@MainActor
private final class SortOrderRecorder {
    var order = [KeyPathComparator(\ItemRow.size, order: .reverse)]
    private(set) var writes: [[KeyPathComparator<ItemRow>]] = []

    func record(_ newOrder: [KeyPathComparator<ItemRow>]) {
        order = newOrder
        writes.append(newOrder)
    }
}
