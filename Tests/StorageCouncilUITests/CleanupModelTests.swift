import Foundation
import Testing
import StorageCouncilCleanup
@testable import StorageCouncilCore
@testable import StorageCouncilUI

@MainActor
@Suite struct CleanupModelTests {
    private func model(_ fixture: CleanupFixture, mover: FakeTrashMover, folders: [String] = ["allowed"]) -> CleanupModel {
        CleanupModel(store: InMemoryCleanupFolders(folders.map(fixture.url)), mover: mover, basePolicy: fixture.basePolicy)
    }

    @Test func movesOnlyTheCheckedItemsAndReportsTheirSize() async throws {
        let fixture = try CleanupFixture()
        try fixture.file("allowed/keep.mov")
        try fixture.file("allowed/move.mov", bytes: 50_000)
        let mover = FakeTrashMover(fixture)
        let cleanup = model(fixture, mover: mover)
        var moved: [URL] = []
        cleanup.onMoved = { moved += $0 }

        await cleanup.check([fixture.candidate("allowed/keep.mov"), fixture.candidate("allowed/move.mov")])
        let proposal = try #require(cleanup.proposal)
        #expect(cleanup.included == [fixture.url("allowed/keep.mov"), fixture.url("allowed/move.mov")])
        let planned = try #require(proposal.entries.first { $0.id == fixture.url("allowed/move.mov") })
        cleanup.included.remove(fixture.url("allowed/keep.mov"))
        await cleanup.confirm()

        let summary = try #require(cleanup.summary)
        #expect(mover.requestedNames == ["move.mov"])
        #expect(fixture.exists("allowed/keep.mov"))
        #expect(!fixture.exists("allowed/move.mov"))
        #expect(summary.moved.map(\.url) == [fixture.url("allowed/move.mov")])
        #expect(summary.movedBytes == planned.item.allocatedSize)
        #expect(summary.movedBytes >= 50_000)
        #expect(summary.destinations.count == 1)
        #expect(summary.failures.isEmpty)
        #expect(moved == [fixture.url("allowed/move.mov")])
    }

    @Test func offersNothingUntilAFolderIsAdded() async throws {
        let fixture = try CleanupFixture()
        try fixture.file("allowed/a.mov")
        let mover = FakeTrashMover(fixture)
        let cleanup = model(fixture, mover: mover, folders: [])

        await cleanup.check([fixture.candidate("allowed/a.mov")])
        let proposal = try #require(cleanup.proposal)
        await cleanup.confirm()

        #expect(proposal.entries.isEmpty)
        #expect(proposal.refusals.map(\.reason) == [.notEligible])
        #expect(proposal.refusesIneligibleItems)
        #expect(cleanup.proposal != nil)
        #expect(mover.requestedNames.isEmpty)
        #expect(fixture.exists("allowed/a.mov"))
    }

    /// The engine resolves the temporary directory's path, so its item URLs
    /// are spelled differently from the scan URLs.
    @Test func matchesPlannedItemsToTheirRowsWhenSomeAreRefused() async throws {
        let fixture = try CleanupFixture()
        try fixture.file("allowed/a.mov", bytes: 10_000)
        try fixture.file("outside/b.mov")
        try fixture.folder("allowed/sub")
        try fixture.file("allowed/sub/c.mov", bytes: 70_000)
        try fixture.file("protected/d.mov")
        let cleanup = model(fixture, mover: FakeTrashMover(fixture))
        let names = ["allowed/a.mov", "outside/b.mov", "allowed/sub/c.mov", "protected/d.mov"]

        await cleanup.check(names.map(fixture.candidate))
        let proposal = try #require(cleanup.proposal)

        #expect(proposal.entries.map(\.id) == [fixture.url("allowed/a.mov"), fixture.url("allowed/sub/c.mov")])
        for entry in proposal.entries {
            #expect(entry.item.url.lastPathComponent == entry.candidate.name)
            #expect(entry.item.url.path != entry.candidate.url.path)
        }
        let sizes = proposal.entries.map(\.item.allocatedSize)
        #expect(sizes[0] < sizes[1])
        #expect(proposal.refusals.map(\.id) == [fixture.url("outside/b.mov"), fixture.url("protected/d.mov")])
        #expect(proposal.refusals.map(\.reason) == [.notEligible, .protectedLocation])
    }

    @Test func offersNothingWhenThePlanDoesNotMatchTheSelection() async throws {
        let fixture = try CleanupFixture()
        try fixture.file("allowed/a.mov")
        try fixture.file("allowed/b.mov")
        var policy = fixture.basePolicy
        policy.allowedFolders = [fixture.url("allowed")]
        let plan = CleanupEngine(policy: policy, mover: FakeTrashMover(fixture)).plan([fixture.url("allowed/a.mov")])

        let proposal = CleanupProposal(plan: plan, candidates: [fixture.candidate("allowed/a.mov"), fixture.candidate("allowed/b.mov")])

        #expect(proposal.entries.isEmpty)
        #expect(proposal.refusals.count == 2)
        #expect(proposal.refusals.allSatisfy { $0.reason == nil })
    }

    @Test func leavesAnItemThatChangedAfterTheCheckInPlace() async throws {
        let fixture = try CleanupFixture()
        try fixture.file("allowed/a.mov", bytes: 10_000)
        let mover = FakeTrashMover(fixture)
        let cleanup = model(fixture, mover: mover)
        var moved: [URL] = []
        cleanup.onMoved = { moved += $0 }

        await cleanup.check([fixture.candidate("allowed/a.mov")])
        try fixture.file("allowed/a.mov", bytes: 90_000)
        await cleanup.confirm()

        let summary = try #require(cleanup.summary)
        #expect(summary.moved.isEmpty)
        #expect(summary.movedBytes == 0)
        #expect(summary.failures.map(\.explanation) == ["It changed after it was checked. It was left in place."])
        #expect(mover.requestedNames.isEmpty)
        #expect(fixture.exists("allowed/a.mov"))
        #expect(moved.isEmpty)
    }

    @Test func refusesItemsWhoseFolderWasRemovedBeforeConfirming() async throws {
        let fixture = try CleanupFixture()
        try fixture.file("allowed/a.mov")
        let mover = FakeTrashMover(fixture)
        let cleanup = model(fixture, mover: mover)

        await cleanup.check([fixture.candidate("allowed/a.mov")])
        #expect(cleanup.proposal?.entries.count == 1)
        cleanup.removeFolder(fixture.url("allowed"))
        await cleanup.confirm()

        let summary = try #require(cleanup.summary)
        #expect(summary.failures.map(\.explanation) == ["It is not inside a folder you added in Settings. It was left in place."])
        #expect(mover.requestedNames.isEmpty)
        #expect(fixture.exists("allowed/a.mov"))
    }

    @Test func reportsAVolumeWithoutATrash() async throws {
        let fixture = try CleanupFixture()
        try fixture.file("allowed/a.mov")
        let cleanup = model(fixture, mover: FakeTrashMover(fixture, unavailable: true))

        await cleanup.check([fixture.candidate("allowed/a.mov")])
        await cleanup.confirm()

        #expect(cleanup.summary?.failures.map(\.explanation) == ["Its disk has no Trash. It was left in place."])
        #expect(fixture.exists("allowed/a.mov"))
    }

    @Test func keepsGoingAfterAFailedMove() async throws {
        let fixture = try CleanupFixture()
        try fixture.file("allowed/a.mov")
        try fixture.file("allowed/b.mov")
        let mover = FakeTrashMover(fixture, failing: ["a.mov"])
        let cleanup = model(fixture, mover: mover)

        await cleanup.check([fixture.candidate("allowed/a.mov"), fixture.candidate("allowed/b.mov")])
        await cleanup.confirm()

        let summary = try #require(cleanup.summary)
        #expect(mover.requestedNames == ["a.mov", "b.mov"])
        #expect(summary.failures.map(\.candidate.name) == ["a.mov"])
        #expect(summary.failures.first?.explanation.hasPrefix("macOS could not move it: ") == true)
        #expect(summary.moved.map(\.name) == ["b.mov"])
    }

    @Test func confirmsNothingWhenEveryItemIsUnchecked() async throws {
        let fixture = try CleanupFixture()
        try fixture.file("allowed/a.mov")
        let mover = FakeTrashMover(fixture)
        let cleanup = model(fixture, mover: mover)

        await cleanup.check([fixture.candidate("allowed/a.mov")])
        cleanup.included = []
        await cleanup.confirm()

        #expect(cleanup.proposal != nil)
        #expect(mover.requestedNames.isEmpty)
    }

    @Test func movesEachItemOnceWhenConfirmedTwice() async throws {
        let fixture = try CleanupFixture()
        try fixture.file("allowed/a.mov")
        let mover = FakeTrashMover(fixture)
        let cleanup = model(fixture, mover: mover)

        await cleanup.check([fixture.candidate("allowed/a.mov")])
        cleanup.confirmMove()
        let first = try #require(cleanup.moveTask)
        cleanup.confirmMove()
        let second = try #require(cleanup.moveTask)
        await first.value
        await second.value

        #expect(mover.requestedNames == ["a.mov"])
        #expect(cleanup.summary?.moved.count == 1)
    }

    @Test func cancellingDuringTheCheckDiscardsItsResult() async throws {
        let fixture = try CleanupFixture()
        try fixture.file("allowed/a.mov")
        let cleanup = model(fixture, mover: FakeTrashMover(fixture))

        cleanup.begin([fixture.candidate("allowed/a.mov")])
        let check = try #require(cleanup.checkTask)
        #expect(cleanup.isBusy)
        cleanup.dismiss()
        await check.value

        #expect(cleanup.stage == nil)
        #expect(cleanup.included.isEmpty)
    }

    @Test func cannotBeDismissedWhileMoving() async throws {
        let fixture = try CleanupFixture()
        try fixture.file("allowed/a.mov")
        let gate = DispatchSemaphore(value: 0)
        let cleanup = model(fixture, mover: FakeTrashMover(fixture, gate: gate))

        await cleanup.check([fixture.candidate("allowed/a.mov")])
        cleanup.confirmMove()
        let move = try #require(cleanup.moveTask)
        try await waitUntil { cleanup.isBusy }
        cleanup.dismiss()
        #expect(cleanup.isBusy)
        gate.signal()
        await move.value

        #expect(cleanup.summary?.moved.count == 1)
    }

    @Test func aNewerCheckReplacesACancelledOne() async throws {
        let fixture = try CleanupFixture()
        try fixture.file("allowed/a.mov")
        try fixture.file("allowed/b.mov")
        let cleanup = model(fixture, mover: FakeTrashMover(fixture))
        let first = PlanGate()
        let second = PlanGate()
        cleanup.planner = { engine, urls in
            await (urls.first?.lastPathComponent == "a.mov" ? first : second).wait()
            return engine.plan(urls)
        }

        cleanup.begin([fixture.candidate("allowed/a.mov")])
        let firstCheck = try #require(cleanup.checkTask)
        cleanup.dismiss()
        cleanup.begin([fixture.candidate("allowed/b.mov")])
        let secondCheck = try #require(cleanup.checkTask)
        await first.open()
        await firstCheck.value
        #expect(cleanup.isBusy)
        await second.open()
        await secondCheck.value

        #expect(cleanup.proposal?.entries.map(\.candidate.name) == ["b.mov"])
    }

    @Test func offersAnItemInsideASelectedFolderOnlyWithTheFolder() async throws {
        let fixture = try CleanupFixture()
        try fixture.folder("allowed/project")
        try fixture.file("allowed/project/inside.mov", bytes: 30_000)
        try fixture.file("allowed/projects.mov")
        let mover = FakeTrashMover(fixture)
        let cleanup = model(fixture, mover: mover)

        await cleanup.check([fixture.candidate("allowed/project/inside.mov"), fixture.candidate("allowed/project"),
                             fixture.candidate("allowed/projects.mov")])
        let proposal = try #require(cleanup.proposal)
        #expect(proposal.entries.map(\.candidate.name) == ["project", "projects.mov"])
        #expect(proposal.nested.map(\.candidate.name) == ["inside.mov"])
        #expect(proposal.nested.map(\.folder) == [fixture.url("allowed/project")])
        #expect(cleanup.included == [fixture.url("allowed/project"), fixture.url("allowed/projects.mov")])
        cleanup.included.remove(fixture.url("allowed/projects.mov"))
        await cleanup.confirm()

        let summary = try #require(cleanup.summary)
        #expect(mover.requestedNames == ["project"])
        #expect(summary.failures.isEmpty)
        #expect(summary.moved.map(\.name) == ["project"])
        #expect(summary.movedBytes == proposal.entries[0].item.allocatedSize)
        #expect(fixture.exists("allowed/projects.mov"))
    }

    @Test func leavesANestedItemWhenItsFolderIsUnchecked() async throws {
        let fixture = try CleanupFixture()
        try fixture.folder("allowed/project/inner")
        try fixture.file("allowed/project/inner/a.mov")
        try fixture.file("allowed/b.mov")
        let mover = FakeTrashMover(fixture)
        let cleanup = model(fixture, mover: mover)

        await cleanup.check([fixture.candidate("allowed/project/inner/a.mov"), fixture.candidate("allowed/project/inner"),
                             fixture.candidate("allowed/project"), fixture.candidate("allowed/b.mov")])
        let proposal = try #require(cleanup.proposal)
        #expect(proposal.entries.map(\.candidate.name) == ["project", "b.mov"])
        #expect(proposal.nested.map(\.folder) == [fixture.url("allowed/project"), fixture.url("allowed/project")])
        #expect(proposal.nested[0].explanation(included: cleanup.included) == "It is inside another selected folder and moves with it.")
        cleanup.included.remove(fixture.url("allowed/project"))
        #expect(proposal.nested[0].explanation(included: cleanup.included) == "Its folder is unchecked, so it stays in place.")
        await cleanup.confirm()

        #expect(mover.requestedNames == ["b.mov"])
        #expect(fixture.exists("allowed/project/inner/a.mov"))
    }

    @Test func listsARefusedItemInsideAnOfferedFolderWithTheFolder() async throws {
        let fixture = try CleanupFixture()
        try fixture.folder("allowed/project")
        try fixture.file("allowed/project/real.mov")
        try requireTemporary(fixture.url("allowed/project/link.mov"))
        try FileManager.default.createSymbolicLink(at: fixture.url("allowed/project/link.mov"), withDestinationURL: fixture.url("allowed/project/real.mov"))
        let cleanup = model(fixture, mover: FakeTrashMover(fixture))

        await cleanup.check([fixture.candidate("allowed/project"), fixture.candidate("allowed/project/link.mov")])

        #expect(cleanup.proposal?.entries.map(\.candidate.name) == ["project"])
        #expect(cleanup.proposal?.nested.map(\.candidate.name) == ["link.mov"])
        #expect(cleanup.proposal?.refusals.isEmpty == true)
    }

    @Test func offersAnItemInsideARefusedFolderOnItsOwn() async throws {
        let fixture = try CleanupFixture()
        try fixture.folder("allowed/sub")
        try fixture.file("allowed/sub/a.mov")
        let cleanup = model(fixture, mover: FakeTrashMover(fixture), folders: ["allowed/sub"])

        await cleanup.check([fixture.candidate("allowed/sub"), fixture.candidate("allowed/sub/a.mov")])

        #expect(cleanup.proposal?.entries.map(\.candidate.name) == ["a.mov"])
        #expect(cleanup.proposal?.nested.isEmpty == true)
        #expect(cleanup.proposal?.refusals.map(\.reason) == [.notEligible])
    }

    @Test func callsFoldersThatReachAppDataBroad() throws {
        let fixture = try CleanupFixture()
        let home = try fixture.folder("home")
        let cleanup = CleanupModel(store: InMemoryCleanupFolders(), mover: FakeTrashMover(fixture), basePolicy: fixture.basePolicy, home: home)

        for path in ["/", "/Users", "/Volumes", "/System/Volumes/Data", "/System/Volumes/Data/Users"] {
            #expect(cleanup.isBroad(URL(filePath: path, directoryHint: .isDirectory)), "\(path)")
        }
        #expect(cleanup.isBroad(home))
        #expect(cleanup.isBroad(try fixture.folder("home/Library")))
        #expect(!cleanup.isBroad(try fixture.folder("home/Library/Caches")))
        #expect(!cleanup.isBroad(fixture.url("allowed")))
        #expect(!cleanup.isBroad(try fixture.folder("home/Downloads")))
    }

    @Test func storesAddedFoldersOnceAndByTheirResolvedPath() throws {
        let fixture = try CleanupFixture()
        try requireTemporary(fixture.url("link"))
        try FileManager.default.createSymbolicLink(at: fixture.url("link"), withDestinationURL: fixture.url("allowed"))
        let store = InMemoryCleanupFolders()
        let cleanup = CleanupModel(store: store, mover: FakeTrashMover(fixture), basePolicy: fixture.basePolicy)

        cleanup.addFolders([fixture.url("allowed"), fixture.url("link"), fixture.url("outside")])

        let resolved = fixture.url("allowed").resolvingSymlinksInPath().standardizedFileURL.path
        #expect(cleanup.folders.map(\.path) == [resolved, fixture.url("outside").resolvingSymlinksInPath().standardizedFileURL.path])
        #expect(store.saved == cleanup.folders)
        cleanup.removeFolder(cleanup.folders[0])
        #expect(store.saved.count == 1)
        #expect(CleanupModel(store: store, mover: FakeTrashMover(fixture), basePolicy: fixture.basePolicy).folders == store.saved)
    }

    @Test func explainsEveryRefusal() {
        let refusals: [CleanupRefusal] = [
            .invalidPath, .missing, .unreadable, .symbolicLink, .unsupportedType, .protectedLocation,
            .containsProtectedLocation, .volumeRoot, .tooShallow, .notEligible, .containsVolume, .pathRedirected, .changed,
        ]
        let explanations = Set(refusals.map(\.explanation))
        #expect(explanations.count == refusals.count)
        #expect(explanations.allSatisfy { !$0.isEmpty && $0.hasSuffix(".") })
    }
}

/// Cleanup as the window drives it: from the table's selection to hidden rows.
@MainActor
@Suite struct ScanModelCleanupTests {
    private func scanModel(_ fixture: CleanupFixture, mover: FakeTrashMover) -> ScanModel {
        let cleanup = CleanupModel(store: InMemoryCleanupFolders([fixture.url("allowed")]), mover: mover, basePolicy: fixture.basePolicy)
        return ScanModel(root: fixture.root, scanner: DirectoryScanner(), cleanup: cleanup)
    }

    @Test func hidesMovedRowsUntilTheNextScan() async throws {
        let fixture = try CleanupFixture()
        try fixture.file("allowed/a.mov", bytes: 20_000)
        try fixture.file("allowed/b.mov", bytes: 40_000)
        let mover = FakeTrashMover(fixture)
        let model = scanModel(fixture, mover: mover)
        let cleanup = try #require(model.cleanup)
        await model.scan()
        model.selectedCategory = .videos
        let a = try #require(model.itemRows.first { $0.name == "a.mov" }).id
        model.selectedItems = [a]

        model.startCleanup(model.selectedItems)
        await cleanup.checkTask?.value
        #expect(cleanup.proposal?.entries.map(\.id) == [a])
        await cleanup.confirm()

        #expect(model.itemRows.map(\.name) == ["b.mov"])
        #expect(model.selectedItems.isEmpty)
        #expect(model.movedItems == [a])

        cleanup.dismiss()
        await model.scan()
        #expect(model.movedItems.isEmpty)
        #expect(!model.itemRows.contains { $0.id == a })
    }

    @Test func hidesRowsInsideAMovedFolderButNotItsSiblings() async throws {
        let fixture = try CleanupFixture()
        try fixture.folder("allowed/project")
        try fixture.folder("allowed/projects")
        try fixture.file("allowed/project/inside.mov")
        try fixture.file("allowed/projects/sibling.mov")
        let model = scanModel(fixture, mover: FakeTrashMover(fixture))
        await model.scan()
        model.selectedCategory = .videos
        let folder = try #require(model.itemRows.first { $0.name == "inside.mov" }).id.deletingLastPathComponent()

        model.cleanup?.onMoved([folder])

        #expect(model.itemRows.map(\.name) == ["sibling.mov"])
    }

    @Test func offersCleanupOnlyForListedRowsInTableOrder() async throws {
        let fixture = try CleanupFixture()
        try fixture.file("allowed/small.mov", bytes: 10_000)
        try fixture.file("allowed/large.mov", bytes: 80_000)
        let model = scanModel(fixture, mover: FakeTrashMover(fixture))
        let cleanup = try #require(model.cleanup)
        await model.scan()
        model.selectedCategory = .videos
        let rows = model.itemRows.map(\.id)

        model.startCleanup(Set(rows + [fixture.url("allowed/unlisted.mov")]))
        await cleanup.checkTask?.value

        #expect(cleanup.proposal?.entries.map(\.id) == rows)
        #expect(cleanup.proposal?.refusals.isEmpty == true)
    }

    /// A move that lands while a scan runs may be missing from that scan's
    /// result, so it stays hidden until the next scan.
    @Test func keepsAMoveMadeDuringAScanHiddenUntilTheNextScan() async throws {
        let fixture = try CleanupFixture()
        try fixture.file("allowed/a.mov")
        try fixture.file("allowed/b.mov")
        let model = scanModel(fixture, mover: FakeTrashMover(fixture))
        await model.scan()
        model.selectedCategory = .videos
        let a = try #require(model.itemRows.first { $0.name == "a.mov" }).id
        let b = try #require(model.itemRows.first { $0.name == "b.mov" }).id
        model.cleanup?.onMoved([a])

        let scan = Task { await model.scan() }
        await Task.yield()
        try #require(model.isScanning)
        model.cleanup?.onMoved([b])
        await scan.value

        #expect(model.movedItems == [b])
        #expect(!model.itemRows.contains { $0.id == b })
        await model.scan()
        #expect(model.movedItems.isEmpty)
    }

    @Test func startsNoCleanupDuringAScan() async throws {
        let fixture = try CleanupFixture()
        try fixture.file("allowed/a.mov")
        let model = scanModel(fixture, mover: FakeTrashMover(fixture))
        await model.scan()
        model.selectedCategory = .videos
        let rows = Set(model.itemRows.map(\.id))

        let scan = Task { await model.scan() }
        await Task.yield()
        try #require(model.isScanning)
        model.startCleanup(rows)
        #expect(model.cleanup?.stage == nil)
        await scan.value
    }

    @Test func dropsSelectedRowsInsideAMovedFolder() async throws {
        let fixture = try CleanupFixture()
        try fixture.folder("allowed/project")
        try fixture.file("allowed/project/inside.mov")
        try fixture.file("allowed/other.mov")
        let model = scanModel(fixture, mover: FakeTrashMover(fixture))
        await model.scan()
        model.selectedCategory = .videos
        let inside = try #require(model.itemRows.first { $0.name == "inside.mov" }).id
        let other = try #require(model.itemRows.first { $0.name == "other.mov" }).id
        model.selectedItems = [inside, other]

        model.cleanup?.onMoved([inside.deletingLastPathComponent()])

        #expect(model.selectedItems == [other])
    }

    @Test func startsNoCleanupWithoutACleanupModel() async throws {
        let fixture = try CleanupFixture()
        try fixture.file("allowed/a.mov")
        let model = ScanModel(root: fixture.root, scanner: DirectoryScanner())
        await model.scan()
        model.selectedCategory = .videos

        model.startCleanup(Set(model.itemRows.map(\.id)))

        #expect(model.cleanup == nil)
        #expect(model.itemRows.count == 1)
    }
}
