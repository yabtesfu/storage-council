import Foundation
import Testing
@testable import StorageCouncilCleanup

private func engine(_ fixture: Fixture, _ mover: FakeTrashMover? = nil) -> CleanupEngine {
    CleanupEngine(policy: fixture.policy, mover: mover ?? FakeTrashMover(fixture))
}

/// Plans one item, applies a change, performs, and expects the item to be
/// refused without the mover being asked.
private func expectRefusal(
    _ expected: CleanupRefusal,
    planning path: String,
    in fixture: Fixture,
    after change: () throws -> Void,
    sourceLocation: SourceLocation = #_sourceLocation
) throws {
    let mover = FakeTrashMover(fixture)
    let engine = engine(fixture, mover)
    let plan = engine.plan([fixture.url(path)])
    #expect(plan.refused.isEmpty, sourceLocation: sourceLocation)
    try #require(plan.items.count == 1, sourceLocation: sourceLocation)
    try change()
    let report = engine.perform(plan)
    #expect(report.outcomes.map(\.result) == [.failed(.refused(expected))], sourceLocation: sourceLocation)
    #expect(mover.requestedNames.isEmpty, sourceLocation: sourceLocation)
    #expect(report.movedBytes == 0, sourceLocation: sourceLocation)
}

private func planRefusal(_ url: URL, _ policy: CleanupPolicy, _ fixture: Fixture) -> [CleanupRefusal] {
    CleanupEngine(policy: policy, mover: FakeTrashMover(fixture)).plan([url]).refused.map(\.reason)
}

/// True on the default APFS format.
private let ignoresLetterCase = FileIdentity(atPath: "/users") != nil

@Suite struct FixtureGuardTests {
    @Test func acceptsOnlyPathsInsideTheTemporaryDirectory() throws {
        let temporary = ResolvedPath(existingOrLiteral: FileManager.default.temporaryDirectory).string
        try requireTemporary(URL(filePath: temporary).appending(path: "anything"))

        for path in [temporary, temporary + "-sibling/file", temporary + "-sibling", "/", "/Users/someone/file"] {
            #expect(throws: (any Error).self, "\(path)") { try requireTemporary(URL(filePath: path)) }
        }
    }

    @Test func rejectsALinkParentThatLeavesTheTemporaryDirectory() throws {
        let fixture = try Fixture()
        defer { fixture.tearDown() }
        let link = try fixture.link("allowed/escape", to: URL(filePath: "/Users"))
        #expect(throws: (any Error).self) { try requireTemporary(link.appending(path: "Shared")) }
    }
}

@Suite struct MoveTests {
    @Test func movesAFileAndReportsItsAllocatedBytes() throws {
        let fixture = try Fixture()
        defer { fixture.tearDown() }
        let file = try fixture.file("allowed/a.txt")
        let engine = engine(fixture)

        let plan = engine.plan([file])
        let report = engine.perform(plan)

        let item = try #require(plan.items.first)
        #expect(item.allocatedSize > 0)
        #expect(report.movedBytes == item.allocatedSize)
        #expect(!fixture.exists("allowed/a.txt"))
        guard case .moved(let destination?) = report.outcomes.first?.result else {
            Issue.record("not moved: \(report.outcomes)")
            return
        }
        #expect(try String(contentsOf: destination, encoding: .utf8) == "data")
    }

    @Test func movesAFolderWithoutFollowingLinksInside() throws {
        let fixture = try Fixture()
        defer { fixture.tearDown() }
        try fixture.folder("allowed/project/nested")
        try fixture.file("allowed/project/nested/a.txt")
        try fixture.file("outside/kept.txt", String(repeating: "x", count: 100_000))
        _ = try fixture.link("allowed/project/shortcut", to: fixture.url("outside"))
        let engine = engine(fixture)

        let plan = engine.plan([fixture.url("allowed/project")])
        let report = engine.perform(plan)

        #expect(try #require(plan.items.first).allocatedSize < 100_000)
        #expect(report.movedBytes > 0)
        #expect(!fixture.exists("allowed/project"))
        #expect(fixture.exists("outside/kept.txt"))
    }

    /// Enough entries to need several reads of the directory.
    @Test func recordsEveryEntryOfALargeFolder() throws {
        let fixture = try Fixture()
        defer { fixture.tearDown() }
        try fixture.folder("allowed/large")
        for index in 0..<3000 {
            try fixture.file("allowed/large/file-\(index)")
        }

        let items = engine(fixture).plan([fixture.url("allowed/large")]).items

        #expect(items.first?.contents.count == 3000)
    }

    @Test func countsHardLinkedBytesOnce() throws {
        let fixture = try Fixture()
        defer { fixture.tearDown() }
        try fixture.folder("allowed/single")
        try fixture.folder("allowed/linked")
        for folder in ["single", "linked"] {
            try fixture.file("allowed/\(folder)/a", String(repeating: "x", count: 100_000))
        }
        try FileManager.default.linkItem(at: fixture.url("allowed/linked/a"), to: fixture.url("allowed/linked/b"))

        let items = engine(fixture).plan([fixture.url("allowed/single"), fixture.url("allowed/linked")]).items

        try #require(items.count == 2)
        #expect(items[0].allocatedSize == items[1].allocatedSize)
    }

    @Test func countsBytesSharedBetweenMovedItemsOnce() throws {
        let fixture = try Fixture()
        defer { fixture.tearDown() }
        try fixture.folder("allowed/one")
        try fixture.folder("allowed/two")
        try fixture.file("allowed/one/a", String(repeating: "x", count: 100_000))
        try FileManager.default.linkItem(at: fixture.url("allowed/one/a"), to: fixture.url("allowed/two/a"))
        let engine = engine(fixture)
        let plan = engine.plan([fixture.url("allowed/one"), fixture.url("allowed/two")])

        // Built directly: moving one folder changes the shared file's change
        // time, so the engine would refuse the other.
        let both = CleanupReport(outcomes: plan.items.map { .init(item: $0, result: .moved(to: nil)) })

        let size = try #require(plan.items.first).allocatedSize
        #expect(both.movedBytes == size)
    }

    @Test func reportsEveryItemAfterAPartialFailure() throws {
        let fixture = try Fixture()
        defer { fixture.tearDown() }
        let urls = try ["a", "b", "c", "d"].map { try fixture.file("allowed/\($0)") }
        let mover = FakeTrashMover(fixture, failing: ["b"])
        let engine = engine(fixture, mover)

        let plan = engine.plan(urls)
        try fixture.file("allowed/c", "longer than before")
        let report = engine.perform(plan)

        let results = report.outcomes.map(\.result)
        try #require(results.count == 4)
        if case .moved = results[0] {} else { Issue.record("a: \(results[0])") }
        if case .failed(.moveFailed) = results[1] {} else { Issue.record("b: \(results[1])") }
        #expect(results[2] == .failed(.refused(.changed)))
        if case .moved = results[3] {} else { Issue.record("d: \(results[3])") }
        #expect(mover.requestedNames == ["a", "b", "d"])
        #expect(report.movedBytes == plan.items[0].allocatedSize + plan.items[3].allocatedSize)
        #expect(fixture.exists("allowed/b"))
        #expect(fixture.exists("allowed/c"))
    }

    @Test func performsAChosenSubsetAgainstTheOriginalRecords() throws {
        let fixture = try Fixture()
        defer { fixture.tearDown() }
        let urls = try ["a", "b"].map { try fixture.file("allowed/\($0)") }
        let engine = engine(fixture)
        let shown = engine.plan(urls)
        try fixture.file("allowed/a", "edited after it was shown")

        let report = engine.perform(shown.keeping { $0.url.lastPathComponent == "a" })

        #expect(report.outcomes.map(\.result) == [.failed(.refused(.changed))])
        #expect(fixture.exists("allowed/b"))
    }

    @Test func leavesTheItemWhenTheTrashIsUnavailable() throws {
        let fixture = try Fixture()
        defer { fixture.tearDown() }
        let file = try fixture.file("allowed/a")
        let engine = engine(fixture, FakeTrashMover(fixture, unavailable: true))

        let report = engine.perform(engine.plan([file]))

        #expect(report.outcomes.map(\.result) == [.failed(.trashUnavailable)])
        #expect(report.movedBytes == 0)
        #expect(fixture.exists("allowed/a"))
    }
}

@Suite struct RevalidationTests {
    @Test func refusesAFileReplacedByALink() throws {
        let fixture = try Fixture()
        defer { fixture.tearDown() }
        try fixture.file("allowed/a")
        try fixture.file("outside/target")

        try expectRefusal(.symbolicLink, planning: "allowed/a", in: fixture) {
            try fixture.rename("allowed/a", to: "outside/original")
            _ = try fixture.link("allowed/a", to: fixture.url("outside/target"))
        }
        #expect(fixture.exists("outside/target"))
    }

    @Test func refusesADifferentFileWithTheSameNameAndSize() throws {
        let fixture = try Fixture()
        defer { fixture.tearDown() }
        try fixture.file("allowed/a")
        try fixture.file("outside/replacement")

        try expectRefusal(.changed, planning: "allowed/a", in: fixture) {
            try fixture.rename("allowed/a", to: "outside/original")
            try fixture.rename("outside/replacement", to: "allowed/a")
        }
    }

    @Test func refusesAFileThatGrew() throws {
        let fixture = try Fixture()
        defer { fixture.tearDown() }
        let file = try fixture.file("allowed/a")

        try expectRefusal(.changed, planning: "allowed/a", in: fixture) {
            let handle = try FileHandle(forWritingTo: file)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data("more".utf8))
            try handle.close()
        }
    }

    @Test func refusesAFileWhoseAttributesChanged() throws {
        let fixture = try Fixture()
        defer { fixture.tearDown() }
        let file = try fixture.file("allowed/a")

        try expectRefusal(.changed, planning: "allowed/a", in: fixture) {
            #expect(chmod(file.path, 0o600) == 0)
        }
    }

    @Test func refusesAMissingItem() throws {
        let fixture = try Fixture()
        defer { fixture.tearDown() }
        try fixture.file("allowed/a")

        try expectRefusal(.missing, planning: "allowed/a", in: fixture) {
            try fixture.rename("allowed/a", to: "outside/a")
        }
    }

    @Test func refusesAParentReplacedByALink() throws {
        let fixture = try Fixture()
        defer { fixture.tearDown() }
        try fixture.folder("allowed/parent")
        try fixture.file("allowed/parent/a")

        try expectRefusal(.pathRedirected, planning: "allowed/parent/a", in: fixture) {
            try fixture.rename("allowed/parent", to: "outside/parent")
            _ = try fixture.link("allowed/parent", to: fixture.url("outside/parent"))
        }
        #expect(fixture.exists("outside/parent/a"))
    }

    @Test func refusesAFolderThatGainedAFile() throws {
        let fixture = try Fixture()
        defer { fixture.tearDown() }
        try fixture.folder("allowed/project/nested")

        try expectRefusal(.changed, planning: "allowed/project", in: fixture) {
            try fixture.file("allowed/project/nested/new")
        }
        #expect(fixture.exists("allowed/project/nested/new"))
    }

    @Test func refusesAFolderWithAnEditedFileDeepInside() throws {
        let fixture = try Fixture()
        defer { fixture.tearDown() }
        try fixture.folder("allowed/project/nested")
        let file = try fixture.file("allowed/project/nested/a", "one")

        try expectRefusal(.changed, planning: "allowed/project", in: fixture) {
            // Written in place, so no folder's own times change.
            let handle = try FileHandle(forWritingTo: file)
            try handle.write(contentsOf: Data("two".utf8))
            try handle.close()
        }
    }

    @Test func refusesAFolderThatCanNoLongerBeReadInFull() throws {
        let fixture = try Fixture()
        defer { fixture.tearDown() }
        let locked = try fixture.folder("allowed/project/locked")
        defer { chmod(locked.path, 0o700) }

        try expectRefusal(.unreadable, planning: "allowed/project", in: fixture) {
            #expect(chmod(locked.path, 0) == 0)
        }
    }

    @Test func refusesAnItemThatBecameProtected() throws {
        let fixture = try Fixture()
        defer { fixture.tearDown() }
        try fixture.file("allowed/a")
        let allowing = engine(fixture)
        let plan = allowing.plan([fixture.url("allowed/a")])
        var policy = fixture.policy
        policy.protectedTrees.append(fixture.url("allowed"))
        let mover = FakeTrashMover(fixture)

        let report = CleanupEngine(policy: policy, mover: mover).perform(plan)

        #expect(report.outcomes.map(\.result) == [.failed(.refused(.protectedLocation))])
        #expect(mover.requestedNames.isEmpty)
    }

    @Test func refusesAFolderChangedWhileItWasBeingRead() throws {
        let fixture = try Fixture()
        defer { fixture.tearDown() }
        try fixture.folder("allowed/project")
        let mover = FakeTrashMover(fixture)
        var engine = engine(fixture, mover)
        let plan = engine.plan([fixture.url("allowed/project")])
        let late = fixture.url("allowed/project/late")
        engine.didReread = { _ = FileManager.default.createFile(atPath: late.path, contents: nil) }

        let report = engine.perform(plan)

        #expect(report.outcomes.map(\.result) == [.failed(.refused(.changed))])
        #expect(mover.requestedNames.isEmpty)
    }
}

/// On a real disk the change time moves along with most other fields, so each
/// field of the record is compared on its own here.
@Suite struct FingerprintTests {
    private static let differences: [String] = ["device", "inode", "type", "size", "modified", "changed"]

    @Test(arguments: differences)
    func differsWhenOneFieldDiffers(field: String) {
        var info = stat()
        info.st_mode = S_IFREG
        let original = Fingerprint(info)
        switch field {
        case "device": info.st_dev = 1
        case "inode": info.st_ino = 1
        case "type": info.st_mode = S_IFDIR
        case "size": info.st_size = 1
        case "modified": info.st_mtimespec.tv_nsec = 1
        default: info.st_ctimespec.tv_nsec = 1
        }
        #expect(Fingerprint(info) != original)
    }
}

@Suite struct MountPointTests {
    @Test func isKnownByEitherSign() throws {
        #expect(try isMountPoint(isVolume: true, device: 1, parentDevice: 1))
        #expect(try isMountPoint(isVolume: false, device: 2, parentDevice: 1))
        #expect(try isMountPoint(isVolume: false, device: 1, parentDevice: 1) == false)
        #expect(throws: CleanupRefusal.unreadable) {
            try isMountPoint(isVolume: nil, device: 1, parentDevice: 1)
        }
    }

    @Test func refusesAFolderHoldingAnotherDevice() throws {
        let fixture = try Fixture()
        defer { fixture.tearDown() }
        let project = try fixture.folder("allowed/project/nested").deletingLastPathComponent()
        let device = try Fingerprint(atPath: project.path).identity.device

        #expect(throws: CleanupRefusal.containsVolume) {
            try contentsRecord(ofFolder: project.path, device: device + 1)
        }
    }
}

@Suite struct PlanningTests {
    @Test func refusesALink() throws {
        let fixture = try Fixture()
        defer { fixture.tearDown() }
        let link = try fixture.link("allowed/link", to: fixture.file("outside/a"))
        #expect(planRefusal(link, fixture.policy, fixture) == [.symbolicLink])
    }

    @Test func refusesANamedPipe() throws {
        let fixture = try Fixture()
        defer { fixture.tearDown() }
        #expect(mkfifo(fixture.url("allowed/pipe").path, 0o600) == 0)
        #expect(planRefusal(fixture.url("allowed/pipe"), fixture.policy, fixture) == [.unsupportedType])
    }

    @Test func refusesDotComponentsAndMissingItems() throws {
        let fixture = try Fixture()
        defer { fixture.tearDown() }
        let dotted = URL(filePath: fixture.root.path + "/allowed/../outside")
        #expect(planRefusal(dotted, fixture.policy, fixture) == [.invalidPath])
        let single = URL(filePath: fixture.root.path + "/allowed/./a")
        #expect(planRefusal(single, fixture.policy, fixture) == [.invalidPath])
        let truncated = try #require(URL(string: fixture.url("allowed/a").absoluteString + "%00z"))
        #expect(planRefusal(truncated, fixture.policy, fixture) == [.invalidPath])
        #expect(planRefusal(fixture.url("allowed/none"), fixture.policy, fixture) == [.missing])
    }

    @Test func refusesAFolderItCannotReadInFull() throws {
        let fixture = try Fixture()
        defer { fixture.tearDown() }
        let locked = try fixture.folder("allowed/project/locked")
        #expect(chmod(locked.path, 0) == 0)
        defer { chmod(locked.path, 0o700) }
        #expect(planRefusal(fixture.url("allowed/project"), fixture.policy, fixture) == [.unreadable])
    }

    @Test func allowsOnlyItemsStrictlyInsideAnAllowedFolder() throws {
        let fixture = try Fixture()
        defer { fixture.tearDown() }
        try fixture.file("outside/a")
        try fixture.folder("allowed-sibling")
        try fixture.file("allowed-sibling/a")
        #expect(planRefusal(fixture.url("allowed"), fixture.policy, fixture) == [.notEligible])
        #expect(planRefusal(fixture.url("outside/a"), fixture.policy, fixture) == [.notEligible])
        #expect(planRefusal(fixture.url("allowed-sibling/a"), fixture.policy, fixture) == [.notEligible])
    }

    @Test func ignoresAnAllowedFolderThatIsALink() throws {
        let fixture = try Fixture()
        defer { fixture.tearDown() }
        try fixture.file("outside/a")
        var policy = fixture.policy
        policy.allowedFolders = [try fixture.link("shortcut", to: fixture.url("outside"))]
        #expect(planRefusal(fixture.url("shortcut/a"), policy, fixture) == [.notEligible])
    }

    @Test func protectsBothALinkAndItsTarget() throws {
        let fixture = try Fixture()
        defer { fixture.tearDown() }
        try fixture.folder("allowed/holder")
        var policy = fixture.policy
        policy.protectedTrees = [try fixture.link("allowed/holder/cloud", to: fixture.url("outside"))]
        policy.allowedFolders = [fixture.root]
        try fixture.file("outside/a")

        #expect(planRefusal(fixture.url("allowed/holder"), policy, fixture) == [.containsProtectedLocation])
        #expect(planRefusal(fixture.url("outside"), policy, fixture) == [.protectedLocation])
        #expect(planRefusal(fixture.url("outside/a"), policy, fixture) == [.protectedLocation])
    }

    @Test func refusesShallowItems() throws {
        let fixture = try Fixture()
        defer { fixture.tearDown() }
        let file = try fixture.file("allowed/a")
        var policy = fixture.policy
        policy.minimumDepth = ResolvedPath(existingOrLiteral: file).components.count + 1
        #expect(planRefusal(file, policy, fixture) == [.tooShallow])
        policy.minimumDepth -= 1
        #expect(planRefusal(file, policy, fixture).isEmpty)
    }

    @Test func protectionWinsInsideAnAllowedFolder() throws {
        let fixture = try Fixture()
        defer { fixture.tearDown() }
        try fixture.file("protected/a")
        try fixture.folder("allowed/holder/keep")
        var policy = fixture.policy
        policy.allowedFolders = [fixture.root]
        policy.protectedFolders = [fixture.url("outside")]
        policy.protectedTrees.append(fixture.url("allowed/holder/keep"))

        #expect(planRefusal(fixture.url("protected"), policy, fixture) == [.protectedLocation])
        #expect(planRefusal(fixture.url("protected/a"), policy, fixture) == [.protectedLocation])
        #expect(planRefusal(fixture.url("outside"), policy, fixture) == [.protectedLocation])
        #expect(planRefusal(fixture.url("allowed/holder"), policy, fixture) == [.containsProtectedLocation])
        #expect(planRefusal(fixture.url("allowed"), policy, fixture) == [.containsProtectedLocation])
    }

    @Test(.enabled(if: ignoresLetterCase))
    func matchesAProtectedItemTypedInAnotherLetterCase() throws {
        let fixture = try Fixture()
        defer { fixture.tearDown() }
        try fixture.folder("allowed/holder/keep")
        var policy = fixture.policy
        policy.allowedFolders = [fixture.root]
        policy.protectedFolders = [fixture.url("outside")]
        policy.protectedTrees.append(fixture.url("allowed/holder/keep"))

        #expect(planRefusal(fixture.url("allowed/HOLDER"), policy, fixture) == [.containsProtectedLocation])
        #expect(planRefusal(fixture.url("PROTECTED"), policy, fixture) == [.protectedLocation])
        #expect(planRefusal(fixture.url("OUTSIDE"), policy, fixture) == [.protectedLocation])
    }

    @Test func matchesProtectedFoldersHoweverThePathIsSpelled() throws {
        let fixture = try Fixture()
        defer { fixture.tearDown() }
        try fixture.file("protected/a")
        try fixture.file("allowed/a")
        var policy = fixture.policy
        policy.allowedFolders = [fixture.root]

        let dataVolume = "/System/Volumes/Data" + fixture.root.path
        #expect(planRefusal(URL(filePath: dataVolume + "/protected/a"), policy, fixture) == [.protectedLocation])
        let allowed = engine(fixture).plan([URL(filePath: dataVolume + "/allowed/a")])
        #expect(allowed.items.map(\.url.path) == [fixture.url("allowed/a").path])
    }
}

@Suite struct ProductionPolicyTests {
    private let home = URL(filePath: "/Users/example", directoryHint: .isDirectory)

    private func refusal(_ path: String, _ policy: CleanupPolicy) throws -> CleanupRefusal? {
        policy.refusal(for: ResolvedPath(existingOrLiteral: URL(filePath: path)))
    }

    @Test func hasNoEligibleFolder() throws {
        let policy = CleanupPolicy.production(home: home)
        #expect(policy.allowedFolders.isEmpty)
        #expect(try refusal("/Users/example/Downloads/a", policy) == .notEligible)
    }

    @Test(arguments: [
        "/", "/Volumes", "/System", "/System/Library/a", "/Library", "/Library/Caches/a",
        "/private", "/private/var", "/private/var/folders/a/b", "/Applications/Example.app",
        "/usr/local/a", "/bin/a", "/sbin/a", "/opt/homebrew/a", "/cores/a", "/dev/a",
        "/Users/example",
        "/Users/example/Library/Mobile Documents", "/Users/example/Library/Mobile Documents/a",
        "/Users/example/Library/CloudStorage/a", "/Users/example/.Trash/a",
    ])
    func protectsSystemAndCloudLocations(path: String) throws {
        var policy = CleanupPolicy.production(home: home)
        // Allowing the whole disk must not lift any protection.
        policy.allowedFolders = [URL(filePath: "/")]
        #expect(try refusal(path, policy) == .protectedLocation)
    }

    @Test(arguments: ["/Users", "/Users/example/Library"])
    func refusesFoldersHoldingProtectedLocations(path: String) throws {
        #expect(try refusal(path, .production(home: home)) == .containsProtectedLocation)
    }

    /// The default scan reports paths under the Data volume's mount point.
    /// Reads `/Users/Shared` and changes nothing.
    @Test func judgesDataVolumePathsLikeTheirUsualSpelling() throws {
        var policy = CleanupPolicy.production(home: home)
        policy.allowedFolders = [URL(filePath: "/")]
        policy.minimumDepth = 3

        let path = try ResolvedPath(URL(filePath: "/System/Volumes/Data/Users/Shared/a"))

        #expect(path.string == "/Users/Shared/a")
        #expect(policy.refusal(for: path) == nil)
        let library = try ResolvedPath(URL(filePath: "/System/Volumes/Data/Library/Caches"))
        #expect(policy.refusal(for: library) == .protectedLocation)
    }

    /// Reads mount points and changes nothing.
    @Test func refusesAMountPointWithNoOtherProtection() throws {
        let policy = CleanupPolicy(allowedFolders: [], protectedTrees: [], protectedFolders: [], minimumDepth: 1)
        #expect(try refusal("/dev", policy) == .volumeRoot)
        #expect(try refusal("/System/Volumes/Data", policy) == .volumeRoot)
    }

    /// Both folders exist and differ. Reads them and changes nothing.
    @Test func keepsTheDataVolumeSpellingForADifferentFolder() throws {
        let spelled = "/System/Volumes/Data/System/Library/a"
        #expect(try ResolvedPath(URL(filePath: spelled)).string == spelled)
    }

    @Test func refusesVolumeRootsAndShallowItems() throws {
        let policy = CleanupPolicy.production(home: home)
        #expect(try refusal("/Volumes/External", policy) == .volumeRoot)
        #expect(try refusal("/Users/example/Downloads", policy) == .tooShallow)
    }

    @Test func refusesTheTemporaryDirectory() throws {
        let fixture = try Fixture()
        defer { fixture.tearDown() }
        let file = try fixture.file("allowed/a")
        var policy = CleanupPolicy.production(home: home)
        policy.allowedFolders = [fixture.root]
        #expect(planRefusal(file, policy, fixture) == [.protectedLocation])
    }
}
