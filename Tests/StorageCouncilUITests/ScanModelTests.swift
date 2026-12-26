import Foundation
import Testing
@testable import StorageCouncilCore
@testable import StorageCouncilUI

@MainActor
@Suite struct ScanModelTests {
    @Test func finishesWithTheResultProgressAndASelection() async throws {
        let fixture = try Fixture()
        try fixture.write("cache/blob", bytes: 40_000)
        try fixture.write("movie.mp4", bytes: 90_000)
        let model = ScanModel(root: fixture.url, scanner: scanner(labelling: fixture, ["cache": .caches]))

        await model.scan()

        #expect(model.phase == .finished)
        let result = try #require(model.result)
        #expect(result.totalLogicalSize == 130_000)
        #expect(model.progress?.filesFound == 2)
        #expect(model.selectedCategory == .videos)
        #expect(model.capacity != nil)
    }

    @Test func keepsTheSelectionWhenTheCategoryStillHasFiles() async throws {
        let fixture = try Fixture()
        try fixture.write("cache/blob", bytes: 40_000)
        try fixture.write("movie.mp4", bytes: 90_000)
        let model = ScanModel(root: fixture.url, scanner: scanner(labelling: fixture, ["cache": .caches]))

        await model.scan()
        model.selectedCategory = .caches
        await model.scan()

        #expect(model.selectedCategory == .caches)
    }

    @Test func keepsThePreviousResultWhenAScanIsCancelled() async throws {
        let fixture = try Fixture()
        try fixture.write("a.mp4", bytes: 10_000)
        let model = ScanModel(root: fixture.url, scanner: scanner(labelling: fixture, [:]))
        await model.scan()
        let previous = try #require(model.result)
        // A result replaced by the cancelled scan would include this file.
        try fixture.write("b.mp4", bytes: 50_000)

        let second = Task { await model.scan() }
        second.cancel()
        await second.value

        #expect(model.phase == .cancelled)
        #expect(model.result?.totalLogicalSize == previous.totalLogicalSize)
    }

    @Test func startScanRunsOneScanAtATime() async throws {
        let fixture = try Fixture()
        try fixture.write("a.mp4", bytes: 10_000)
        let model = ScanModel(root: fixture.url, scanner: scanner(labelling: fixture, [:]))

        model.startScan()
        let first = try #require(model.scanTask)
        model.startScan()

        #expect(model.isScanning)
        #expect(model.scanTask == first)
        await first.value
        #expect(model.phase == .finished)
        #expect(model.result?.totalLogicalSize == 10_000)
    }

    @Test func cancelScanStopsAStartedScan() async throws {
        let fixture = try Fixture()
        try fixture.write("a.mp4", bytes: 10_000)
        let model = ScanModel(root: fixture.url, scanner: scanner(labelling: fixture, [:]))

        model.startScan()
        model.cancelScan()
        await model.scanTask?.value

        #expect(model.phase == .cancelled)
        #expect(model.result == nil)
    }

    @Test func movesTheSelectionWhenItsCategoryIsGone() async throws {
        let fixture = try Fixture()
        try fixture.write("cache/blob", bytes: 40_000)
        try fixture.write("movie.mp4", bytes: 90_000)
        let model = ScanModel(root: fixture.url, scanner: scanner(labelling: fixture, ["cache": .caches]))
        await model.scan()
        model.selectedCategory = .caches

        try fixture.remove("cache")
        await model.scan()

        #expect(model.selectedCategory == .videos)
    }

    @Test func dropsSelectedItemsThatARescanNoLongerLists() async throws {
        let fixture = try Fixture()
        try fixture.write("keep.mp4", bytes: 90_000)
        try fixture.write("gone.mp4", bytes: 40_000)
        let model = ScanModel(root: fixture.url, scanner: scanner(labelling: fixture, [:]))
        await model.scan()
        let items = try #require(model.result?.largestItems[.videos]).map(\.url)
        model.selectedItems = Set(items)
        #expect(model.selectedItems.count == 2)

        try fixture.remove("gone.mp4")
        await model.scan()

        #expect(model.selectedItems.map(\.lastPathComponent) == ["keep.mp4"])
    }

    @Test func listsTheSelectedCategoryInTheTableOrder() async throws {
        let fixture = try Fixture()
        try fixture.write("b.mp4", bytes: 30_000)
        try fixture.write("a.mp4", bytes: 10_000)
        try fixture.write("c.mp4", bytes: 20_000)
        try fixture.write("photo.jpg", bytes: 5_000)
        try fixture.write("art.png", bytes: 3_000)
        let model = ScanModel(root: fixture.url, scanner: scanner(labelling: fixture, [:]))

        await model.scan()
        #expect(model.selectedCategory == .videos)
        #expect(model.itemRows.map(\.name) == ["b.mp4", "c.mp4", "a.mp4"])

        model.itemSortOrder = [KeyPathComparator(\ItemRow.name, comparator: String.StandardComparator.localizedStandard)]
        #expect(model.itemRows.map(\.name) == ["a.mp4", "b.mp4", "c.mp4"])

        // The new category's rows follow the order kept from the last one.
        model.selectedCategory = .images
        #expect(model.itemRows.map(\.name) == ["art.png", "photo.jpg"])
    }

    @Test func aRescanListsItemsInTheChosenOrder() async throws {
        let fixture = try Fixture()
        try fixture.write("b.mp4", bytes: 30_000)
        try fixture.write("a.mp4", bytes: 10_000)
        let model = ScanModel(root: fixture.url, scanner: scanner(labelling: fixture, [:]))
        await model.scan()
        model.itemSortOrder = [KeyPathComparator(\ItemRow.name, comparator: String.StandardComparator.localizedStandard)]

        try fixture.write("c.mp4", bytes: 50_000)
        await model.scan()

        #expect(model.itemRows.map(\.name) == ["a.mp4", "b.mp4", "c.mp4"])
    }

    @Test func showsBuiltInRisksAndSumsThemPerCategory() async throws {
        let fixture = try Fixture()
        try fixture.write("keep.mp4", bytes: 30_000)
        try fixture.write("cache.mp4", bytes: 20_000)
        try fixture.write("other.mp4", bytes: 10_000)
        let advisor = AdvisorModel(engine: FakeAdviceEngine(rules: ["keep.mp4": .high, "cache.mp4": .low]),
                                   keyStore: FakeKeyStore(), preferencesStore: InMemoryPreferences())
        let model = ScanModel(root: fixture.url, scanner: scanner(labelling: fixture, [:]), advisor: advisor)

        await model.scan()

        #expect(model.itemRows.map(\.risk) == [.high, .low, nil])
        let summary = model.riskSummary
        #expect(summary.bytes[.high, default: 0] > 0)
        #expect(summary.bytes[.low, default: 0] > 0)
        #expect(summary.bytes[.medium] == nil)
        #expect(summary.notJudged > 0)
        #expect(summary.total == model.itemRows.map(\.size).reduce(0, +))

        // The first click sorts ascending, which puts the highest risk first.
        model.itemSortOrder = [KeyPathComparator(\ItemRow.riskRank)]
        #expect(model.itemRows.map(\.name) == ["keep.mp4", "cache.mp4", "other.mp4"])
        model.itemSortOrder = [KeyPathComparator(\ItemRow.riskRank, order: .reverse)]
        #expect(model.itemRows.map(\.name) == ["other.mp4", "cache.mp4", "keep.mp4"])
    }

    @Test func aHigherAnswerRaisesTheShownRiskAndResorts() async throws {
        let fixture = try Fixture()
        try fixture.write("cache.mp4", bytes: 20_000)
        try fixture.write("keep.mp4", bytes: 10_000)
        let advisor = AdvisorModel(engine: FakeAdviceEngine(rules: ["cache.mp4": .low, "keep.mp4": .medium], answers: ["cache.mp4": .high]),
                                   keyStore: FakeKeyStore(saved: [.anthropic]), preferencesStore: InMemoryPreferences())
        let model = ScanModel(root: fixture.url, scanner: scanner(labelling: fixture, [:]), advisor: advisor)
        await model.scan()
        model.itemSortOrder = [KeyPathComparator(\ItemRow.riskRank)]
        #expect(model.itemRows.map(\.name) == ["keep.mp4", "cache.mp4"])

        advisor.prepareRequest(for: model.itemRows.map { $0.subject(categoryName: "Videos") })
        advisor.sendPending()
        try await waitUntil { advisor.pendingRequest == nil }

        #expect(model.itemRows.map(\.name) == ["cache.mp4", "keep.mp4"])
        #expect(model.itemRows.first?.risk == .high)
        #expect(advisor.advice[model.itemRows[0].id]?.sourcesDisagree == true)
    }

    @Test func aChangedItemDoesNotKeepAnOldAnswersRisk() async throws {
        let fixture = try Fixture()
        try fixture.write("download.mp4", bytes: 20_000)
        let advisor = AdvisorModel(engine: FakeAdviceEngine(answers: ["download.mp4": .low]),
                                   keyStore: FakeKeyStore(saved: [.anthropic]), preferencesStore: InMemoryPreferences())
        let model = ScanModel(root: fixture.url, scanner: scanner(labelling: fixture, [:]), advisor: advisor)
        await model.scan()
        advisor.prepareRequest(for: model.itemRows.map { $0.subject(categoryName: "Videos") })
        advisor.sendPending()
        try await waitUntil { advisor.pendingRequest == nil }
        #expect(model.itemRows.map(\.risk) == [.low])

        await model.scan()
        #expect(model.itemRows.map(\.risk) == [.low])

        // A different file at the same path.
        try fixture.write("download.mp4", bytes: 90_000)
        await model.scan()
        #expect(model.itemRows.map(\.risk) == [nil])
    }

    @Test func noAdvisorMeansNoRisks() async throws {
        let fixture = try Fixture()
        try fixture.write("a.mp4", bytes: 10_000)
        let model = ScanModel(root: fixture.url, scanner: scanner(labelling: fixture, [:]))

        await model.scan()

        #expect(model.itemRows.map(\.risk) == [nil])
        #expect(!model.riskSummary.hasJudgedItems)
    }

    @Test func clearsTheItemSelectionWhenTheCategoryChanges() {
        let model = ScanModel()
        model.selectedCategory = .videos
        model.selectedItems = [URL(fileURLWithPath: "/tmp/a.mp4")]

        model.selectedCategory = .videos
        #expect(model.selectedItems.count == 1)
        model.selectedCategory = .images
        #expect(model.selectedItems.isEmpty)
    }

    @Test func separatesProtectedItemsCloudPlaceholdersAndOtherFailures() {
        let url = URL(fileURLWithPath: "/tmp/x")
        let counts = UnmeasuredCounts([
            ScanIssue(url: url, kind: .notPermitted),
            ScanIssue(url: url, kind: .notPermitted),
            ScanIssue(url: url, kind: .accessDenied),
            ScanIssue(url: url, kind: .skippedDataless),
            ScanIssue(url: url, kind: .vanished),
            ScanIssue(url: url, kind: .other(domain: "NSPOSIXErrorDomain", code: 5)),
        ])

        #expect(counts.protectedByMacOS == 2)
        #expect(counts.unreadable == 3)
        #expect(counts.cloudOnly == 1)
    }

    @Test func noIssuesMeansNothingUnmeasured() {
        let counts = UnmeasuredCounts([])

        #expect(counts == UnmeasuredCounts(protectedByMacOS: 0, unreadable: 0, cloudOnly: 0))
        #expect(counts.isEmpty)
    }

    /// The section appears whenever any one group is non-empty, including
    /// protected items alone.
    @Test(arguments: [ScanIssue.Kind.notPermitted, .accessDenied, .skippedDataless])
    func oneIssueOfAnyGroupIsNotEmpty(kind: ScanIssue.Kind) {
        #expect(!UnmeasuredCounts([ScanIssue(url: URL(fileURLWithPath: "/tmp/x"), kind: kind)]).isEmpty)
    }

    @Test func fullDiskAccessLinkNamesTheFullDiskAccessPane() {
        #expect(FullDiskAccess.settingsURL.absoluteString == "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
    }

    @Test func reportsAFailureForAMissingRoot() async throws {
        let fixture = try Fixture()
        let missing = fixture.url.appending(path: "missing", directoryHint: .isDirectory)
        let model = ScanModel(root: missing, scanner: DirectoryScanner(folderLabels: [:]))

        await model.scan()

        guard case .failed = model.phase else {
            Issue.record("Expected a failure, got \(model.phase)")
            return
        }
        #expect(model.result == nil)
    }

    @Test func ordersRowsBySizeWithOtherLastAndNoEmptyRows() {
        var result = ScanResult(root: URL(fileURLWithPath: "/"))
        result.directories[0].allocatedSize = 1_000
        result.categories[.other] = total(allocated: 600)
        result.categories[.videos] = total(allocated: 300)
        result.categories[.caches] = total(allocated: 100)
        result.categories[.audio] = SizeTotal()

        let rows = CategoryRow.rows(for: result)

        #expect(rows.map(\.category) == [.videos, .caches, .other])
        #expect(rows.map(\.share) == [0.3, 0.1, 0.6])
    }

    private func total(allocated: Int64) -> SizeTotal {
        var total = SizeTotal()
        total.add(logical: allocated, allocated: allocated)
        return total
    }

    private func scanner(labelling fixture: Fixture, _ labels: [String: FileCategory]) -> DirectoryScanner {
        DirectoryScanner(folderLabels: Dictionary(uniqueKeysWithValues: labels.map { path, category in
            (fixture.url.appending(path: path, directoryHint: .isDirectory), category)
        }))
    }
}

@MainActor
@Suite struct SystemItemListTests {
    private let hidden = SystemItemCheck { $0.lastPathComponent.hasPrefix("system") }

    /// Files whose name starts with "system" stand in for macOS's own.
    private func scanned(advisor: AdvisorModel? = nil) async throws -> (Fixture, ScanModel) {
        let fixture = try Fixture()
        try fixture.write("system.mp4", bytes: 90_000)
        try fixture.write("mine.mp4", bytes: 50_000)
        try fixture.write("mine.png", bytes: 20_000)
        try fixture.write("system.zip", bytes: 10_000)
        let model = ScanModel(root: fixture.url, scanner: DirectoryScanner(folderLabels: [:]), advisor: advisor, systemItems: hidden)
        await model.scan()
        return (fixture, model)
    }

    @Test func systemFilesAreHiddenUntilAskedForAndStillCounted() async throws {
        let (_, model) = try await scanned()
        #expect(model.selectedCategory == .videos)
        #expect(model.itemRows.map(\.name) == ["mine.mp4"] && model.systemItemCount == 1)
        #expect(model.categoryRows.first?.size.logicalSize == 140_000)

        model.showsSystemItems = true
        #expect(model.itemRows.map(\.name) == ["system.mp4", "mine.mp4"] && model.systemItemCount == 1)
        model.selectedItems = Set(model.itemRows.map(\.id))
        model.showsSystemItems = false
        // A hidden row must not stay selected, or an action would include it unseen.
        #expect(model.selectedItems == Set(model.itemRows.map(\.id)) && model.selectedItems.count == 1)
    }

    @Test func anAnalysisCoversEveryTypeWithoutSystemFiles() async throws {
        let (_, model) = try await scanned(advisor: AdvisorModel(engine: FakeAdviceEngine(), keyStore: FakeKeyStore(), preferencesStore: InMemoryPreferences()))
        model.showsSystemItems = true
        #expect(model.analysisSubjects.map(\.url.lastPathComponent) == ["mine.mp4", "mine.png"])
        #expect(model.analysisSubjects.map(\.categoryName) == [FileCategory.videos.title, FileCategory.images.title])
    }
}

/// A uniquely named directory under the system temporary directory, deleted on deinit.
private final class Fixture {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appending(path: "StorageCouncilTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        // Refuse to delete anything outside the temporary directory.
        guard Self.item(url, isInside: FileManager.default.temporaryDirectory),
              url.lastPathComponent.hasPrefix("StorageCouncilTests-")
        else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Removes an item this fixture created. Paths stay inside `url`.
    func remove(_ relativePath: String) throws {
        let item = url.appending(path: relativePath)
        guard Self.item(item, isInside: url) else { return }
        try FileManager.default.removeItem(at: item)
    }

    /// Compares resolved path components, so neither a symbolic link nor
    /// `..` nor a sibling sharing a name prefix can pass.
    private static func item(_ item: URL, isInside folder: URL) -> Bool {
        let itemComponents = item.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let folderComponents = folder.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        return itemComponents.count > folderComponents.count
            && Array(itemComponents.prefix(folderComponents.count)) == folderComponents
    }

    func write(_ relativePath: String, bytes: Int) throws {
        let file = url.appending(path: relativePath)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: bytes).write(to: file)
    }
}
