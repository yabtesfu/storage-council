import Foundation
import Testing
@testable import StorageCouncilCore

@Suite struct FileTypeClassifierTests {
    @Test(arguments: [
        ("mov", FileCategory.videos), ("MOV", .videos), ("mkv", .videos), ("mts", .videos),
        ("jpg", .images), ("HEIC", .images),
        ("mp3", .audio), ("flac", .audio),
        ("pdf", .documents), ("docx", .documents), ("pages", .documents), ("xlsx", .documents),
        ("zip", .archives), ("gz", .archives), ("rar", .archives),
        ("dmg", .diskImages), ("iso", .diskImages), ("raw", .diskImages), ("qcow2", .diskImages),
        ("swift", .developerFiles), ("js", .developerFiles), ("ts", .developerFiles), ("dylib", .developerFiles),
        ("gguf", .aiModels), ("safetensors", .aiModels),
        ("log", .logs),
    ] as [(String, FileCategory)])
    func sortsKnownExtensions(fileExtension: String, expected: FileCategory) {
        var classifier = FileTypeClassifier()
        let normalized = FileTypeClassifier.normalizedExtension(of: fileExtension)
        #expect(classifier.category(forExtension: normalized) == expected)
    }

    // These must fall through to a folder label: their type alone says nothing
    // useful about what the file is for.
    @Test(arguments: ["", "bin", "json", "txt", "plist", "db", "notarealextension"])
    func leavesUninformativeExtensionsUnsorted(fileExtension: String) {
        var classifier = FileTypeClassifier()
        #expect(classifier.category(forExtension: fileExtension) == nil)
    }

    @Test func normalizesExtensions() {
        #expect(FileTypeClassifier.normalizedExtension(of: "MOV") == "mov")
        #expect(FileTypeClassifier.normalizedExtension(of: "0-darwin-arm64") == "")
        #expect(FileTypeClassifier.normalizedExtension(of: "abcdefghijklm") == "")
        #expect(FileTypeClassifier.normalizedExtension(of: "café") == "")
        #expect(FileTypeClassifier.normalizedExtension(of: "") == "")
        #expect(FileTypeClassifier.normalizedExtension(of: "1") == "")
        #expect(FileTypeClassifier.normalizedExtension(of: "001") == "")
        #expect(FileTypeClassifier.normalizedExtension(of: "7z") == "7z")
    }

    @Test func treatsAppAndVirtualMachineBundlesAsWholes() {
        #expect(FileTypeClassifier.bundleRule(forExtension: "app")?.category == .apps)
        #expect(FileTypeClassifier.bundleRule(forExtension: "sparsebundle")?.category == .diskImages)
        #expect(FileTypeClassifier.bundleRule(forExtension: "utm")?.category == .diskImages)
        #expect(FileTypeClassifier.bundleRule(forExtension: "framework") == nil)
    }

    @Test func everyCategoryHasADistinctTitleAndAnExplanation() {
        let titles = FileCategory.allCases.map(\.title)
        #expect(Set(titles).count == titles.count)
        #expect(FileCategory.allCases.allSatisfy { !$0.title.isEmpty && !$0.explanation.isEmpty })
    }
}

@Suite struct ScanCategoryTests {
    @Test func usesTheFileTypeBeforeTheFolderLabel() async throws {
        let fixture = try TemporaryDirectory()
        try fixture.write("cache/clip.mp4", bytes: 30_000)
        try fixture.write("cache/blob", bytes: 20_000)
        try fixture.write("cache/state.json", bytes: 5_000)
        try fixture.write("notes", bytes: 1_000)

        let result = try await scan(fixture, labels: ["cache": .caches])

        #expect(result.categories[.videos]?.logicalSize == 30_000)
        #expect(result.categories[.caches]?.logicalSize == 25_000)
        #expect(result.categories[.caches]?.fileCount == 2)
        #expect(result.categories[.other]?.logicalSize == 1_000)
    }

    @Test func countsEverythingInsideAnAppAsTheApp() async throws {
        let fixture = try TemporaryDirectory()
        try fixture.write("cache/Tool.app/Contents/Info.plist", bytes: 1_000)
        try fixture.write("cache/Tool.app/Contents/Resources/icon.png", bytes: 8_000)
        try fixture.write("cache/Tool.app/Contents/MacOS/Tool", bytes: 40_000)
        try fixture.write("cache/Tool.app/Contents/Frameworks/Lib.framework/Lib", bytes: 2_000)

        let result = try await scan(fixture, labels: ["cache": .caches])

        #expect(result.categories[.apps]?.logicalSize == 51_000)
        #expect(result.categories[.apps]?.fileCount == 4)
        #expect(result.categories[.images] == nil)
        #expect(result.categories[.caches] == nil)
    }

    // Apps name support and cache folders after their bundle identifier, such
    // as ~/Library/Caches/com.example.app, which is not an app bundle.
    @Test func ignoresAFolderNamedLikeAnAppThatIsNotOne() async throws {
        let fixture = try TemporaryDirectory()
        try fixture.write("cache/com.example.app/blob", bytes: 6_000)
        try fixture.write("cache/com.example.app/thumb.png", bytes: 2_000)

        let result = try await scan(fixture, labels: ["cache": .caches])

        #expect(result.categories[.caches]?.logicalSize == 6_000)
        #expect(result.categories[.images]?.logicalSize == 2_000)
        #expect(result.categories[.apps] == nil)
    }

    @Test func recognizesAnAppWhateverTheCaseOfItsExtension() async throws {
        let fixture = try TemporaryDirectory()
        try fixture.write("Tool.APP/Info.plist", bytes: 1_000)
        try fixture.write("Tool.APP/Tool", bytes: 9_000)

        let result = try await scan(fixture, labels: [:])

        #expect(result.categories[.apps]?.logicalSize == 10_000)
    }

    @Test func ignoresFolderLabelsInsideAnApp() async throws {
        let fixture = try TemporaryDirectory()
        try fixture.write("Tool.app/Contents/Info.plist", bytes: 1_000)
        try fixture.write("Tool.app/Contents/Caches/blob", bytes: 5_000)

        let result = try await scan(fixture, labels: ["Tool.app/Contents/Caches": .caches])

        #expect(result.categories[.apps]?.logicalSize == 6_000)
        #expect(result.categories[.caches] == nil)
    }

    @Test func appliesAnAppAboveTheScanRoot() async throws {
        let fixture = try TemporaryDirectory()
        try fixture.write("Tool.app/Contents/Info.plist", bytes: 1_000)
        try fixture.write("Tool.app/Contents/Resources/icon.png", bytes: 8_000)

        let scanner = DirectoryScanner(folderLabels: [:])
        let result = try await scanner.scan(fixture.url.appending(path: "Tool.app/Contents/Resources", directoryHint: .isDirectory))

        #expect(result.categories[.apps]?.logicalSize == 8_000)
    }

    @Test func appliesALabelAboveTheScanRoot() async throws {
        let fixture = try TemporaryDirectory()
        try fixture.write("cache/sub/blob", bytes: 3_000)

        let scanner = DirectoryScanner(folderLabels: [fixture.url.appending(path: "cache", directoryHint: .isDirectory): .caches])
        let result = try await scanner.scan(fixture.url.appending(path: "cache/sub", directoryHint: .isDirectory))

        #expect(result.categories[.caches]?.logicalSize == 3_000)
    }

    @Test func standardLabelsPreferTheMoreSpecificFolder() async throws {
        let fixture = try TemporaryDirectory()
        try fixture.write(".cache/huggingface/hub/blob", bytes: 7_000)
        try fixture.write(".cache/uv/blob", bytes: 2_000)
        try fixture.write("Library/Application Support/Some App/state", bytes: 4_000)

        let scanner = DirectoryScanner(folderLabels: FolderLabels.standard(home: fixture.url))
        let result = try await scanner.scan(fixture.url)

        #expect(result.categories[.aiModels]?.logicalSize == 7_000)
        #expect(result.categories[.appData]?.logicalSize == 4_000)
        #expect(result.categories[.caches]?.logicalSize == 2_000)
    }

    @Test func appliesTheInnermostFolderLabel() async throws {
        let fixture = try TemporaryDirectory()
        try fixture.write("support/settings", bytes: 3_000)
        try fixture.write("support/app/cache/blob", bytes: 7_000)
        try fixture.write("support/app/other-blob", bytes: 11_000)

        let result = try await scan(fixture, labels: ["support": .appData, "support/app/cache": .caches])

        #expect(result.categories[.appData]?.logicalSize == 14_000)
        #expect(result.categories[.caches]?.logicalSize == 7_000)
    }

    @Test func appliesALabelGivenThroughADifferentPath() async throws {
        let fixture = try TemporaryDirectory()
        let elsewhere = try TemporaryDirectory()
        try fixture.write("models/blob", bytes: 9_000)
        try elsewhere.symlink("alias-to-models", pointingTo: fixture.url.appending(path: "models", directoryHint: .isDirectory))

        let scanner = DirectoryScanner(folderLabels: [elsewhere.url.appending(path: "alias-to-models"): .aiModels])
        let result = try await scanner.scan(fixture.url)

        #expect(result.categories[.aiModels]?.logicalSize == 9_000)
    }

    @Test func appliesTheLabelOfTheScanRootItself() async throws {
        let fixture = try TemporaryDirectory()
        try fixture.write("blob", bytes: 4_000)

        let scanner = DirectoryScanner(folderLabels: [fixture.url: .caches])
        let result = try await scanner.scan(fixture.url)

        #expect(result.categories[.caches]?.logicalSize == 4_000)
    }

    @Test func countsAHardLinkedFileInOneCategoryOnce() async throws {
        let fixture = try TemporaryDirectory()
        try fixture.write("a/movie.mp4", bytes: 60_000)
        try fixture.hardLink("a/movie.mp4", as: "b/same-movie.mp4")

        let result = try await scan(fixture, labels: [:])

        #expect(result.categories[.videos]?.fileCount == 1)
        #expect(result.categories[.videos]?.logicalSize == 60_000)
    }

    @Test func labelsTheLargestFiles() async throws {
        let fixture = try TemporaryDirectory()
        try fixture.write("big.zip", bytes: 90_000)
        try fixture.write("cache/blob", bytes: 50_000)
        try fixture.write("Tool.app/Contents/MacOS/Tool", bytes: 20_000)
        try fixture.write("Tool.app/Contents/Info.plist", bytes: 1_000)
        try fixture.write("linked/movie.mp4", bytes: 10_000)
        try fixture.hardLink("linked/movie.mp4", as: "linked/again.mp4")

        let result = try await scan(fixture, labels: ["cache": .caches])

        #expect(result.largestFiles.map(\.category) == [.archives, .caches, .apps, .videos, .apps])
    }

    @Test func categoryTotalsAddUpToTheScanTotals() async throws {
        let fixture = try TemporaryDirectory()
        try fixture.write("a.mp4", bytes: 10_000)
        try fixture.write("b.json", bytes: 2_000)
        try fixture.write("blob", bytes: 3_000)
        try fixture.write("Tool.app/Contents/Info.plist", bytes: 1_000)
        try fixture.write("Tool.app/Contents/MacOS/Tool", bytes: 4_000)
        try fixture.write("deep/er/c.swift", bytes: 5_000)
        try fixture.hardLink("a.mp4", as: "deep/a-again.mp4")
        try fixture.makeSparseFile("disk.raw", logicalSize: 1 << 24)

        let result = try await DirectoryScanner(folderLabels: [fixture.url: .caches]).scan(fixture.url)

        let totals = result.categories.values
        #expect(totals.reduce(0) { $0 + $1.fileCount } == result.totalFileCount)
        #expect(totals.reduce(0) { $0 + $1.logicalSize } == result.totalLogicalSize)
        #expect(totals.reduce(0) { $0 + $1.allocatedSize } == result.totalAllocatedSize)
        #expect(result.categories[.caches]?.fileCount == 2)
    }

    private func scan(_ fixture: TemporaryDirectory, labels: [String: FileCategory]) async throws -> ScanResult {
        let folderLabels = Dictionary(uniqueKeysWithValues: labels.map { path, category in
            (fixture.url.appending(path: path, directoryHint: .isDirectory), category)
        })
        return try await DirectoryScanner(folderLabels: folderLabels).scan(fixture.url)
    }
}

@Suite struct CategoryItemTests {
    @Test func listsEachFolderInsideALabelledFolderAsOneItem() async throws {
        let fixture = try TemporaryDirectory()
        // Sizes differ by more than one 4 KB block, so their order by allocated size is fixed.
        try fixture.write("cache/AppA/blob", bytes: 60_000)
        try fixture.write("cache/AppA/sub/more", bytes: 40_000)
        try fixture.write("cache/AppB/blob", bytes: 30_000)
        try fixture.write("cache/loose", bytes: 10_000)

        let result = try await scan(fixture, labels: ["cache": .caches])

        let items = try #require(result.largestItems[.caches])
        #expect(items.map(\.url.lastPathComponent) == ["AppA", "AppB", "loose"])
        #expect(items.map(\.kind) == [.folder, .folder, .file])
        #expect(items.map(\.size.logicalSize) == [100_000, 30_000, 10_000])
        #expect(items[0].size.fileCount == 2)
    }

    @Test func listsAFileOfAnotherTypeInsideALabelledFolderOnItsOwn() async throws {
        let fixture = try TemporaryDirectory()
        try fixture.write("cache/AppA/blob", bytes: 6_000)
        try fixture.write("cache/AppA/clip.mp4", bytes: 9_000)

        let result = try await scan(fixture, labels: ["cache": .caches])

        #expect(result.largestItems[.caches]?.map(\.size.logicalSize) == [6_000])
        #expect(result.largestItems[.videos]?.map(\.url.lastPathComponent) == ["clip.mp4"])
        #expect(result.largestItems[.videos]?.first?.kind == .file)
    }

    @Test func keepsFilesWhoseTypeMatchesTheLabelInTheFolderItem() async throws {
        let fixture = try TemporaryDirectory()
        try fixture.write("developer/Toolchain/lib.dylib", bytes: 5_000)
        try fixture.write("developer/Toolchain/data", bytes: 1_000)

        let result = try await scan(fixture, labels: ["developer": .developerFiles])

        let items = try #require(result.largestItems[.developerFiles])
        #expect(items.count == 1)
        #expect(items.first?.url.lastPathComponent == "Toolchain")
        #expect(items.first?.size.logicalSize == 6_000)
    }

    @Test func listsAppsAsWholeBundles() async throws {
        let fixture = try TemporaryDirectory()
        try fixture.write("A.app/Contents/Info.plist", bytes: 1_000)
        try fixture.write("A.app/Contents/MacOS/A", bytes: 9_000)
        try fixture.write("A.app/Contents/Library/Helper.app/Contents/Info.plist", bytes: 1_000)
        try fixture.write("A.app/Contents/Library/Helper.app/Contents/MacOS/Helper", bytes: 4_000)
        try fixture.write("B.app/Contents/Info.plist", bytes: 1_000)
        try fixture.write("B.app/Contents/MacOS/B", bytes: 2_000)

        let result = try await scan(fixture, labels: [:])

        let items = try #require(result.largestItems[.apps])
        #expect(items.map(\.url.lastPathComponent) == ["A.app", "B.app"])
        #expect(items.map(\.size.logicalSize) == [15_000, 3_000])
    }

    @Test func countsCachesAndLogsInsideAppContainersUnderTheApp() async throws {
        let fixture = try TemporaryDirectory()
        try fixture.write("containers/com.example.tool/Data/Library/Caches/blob", bytes: 5_000)
        try fixture.write("containers/com.example.tool/Data/Library/Logs/run", bytes: 700)
        try fixture.write("containers/com.example.tool/Data/tmp/scratch", bytes: 300)
        try fixture.write("containers/com.example.tool/Data/Library/Application Support/state", bytes: 2_000)

        let result = try await scan(fixture, labels: ["containers": .appData])

        #expect(result.categories[.caches]?.logicalSize == 5_300)
        #expect(result.categories[.logs]?.logicalSize == 700)
        #expect(result.categories[.appData]?.logicalSize == 2_000)
        #expect(result.largestItems[.caches]?.map(\.url.lastPathComponent) == ["com.example.tool"])
        #expect(result.largestItems[.logs]?.map(\.url.lastPathComponent) == ["com.example.tool"])
        #expect(result.largestItems[.appData]?.map(\.url.lastPathComponent) == ["com.example.tool"])
    }

    @Test func treatsACachesFolderInAppDataAsACacheOnlyUnderLibrary() async throws {
        let fixture = try TemporaryDirectory()
        try fixture.write("containers/com.example.tool/Caches/blob", bytes: 4_000)

        let result = try await scan(fixture, labels: ["containers": .appData])

        #expect(result.categories[.appData]?.logicalSize == 4_000)
        #expect(result.categories[.caches] == nil)
    }

    @Test func listsAnAppInsideALabelledFoldersItemAsItsOwnItem() async throws {
        let fixture = try TemporaryDirectory()
        try fixture.write("cache/AppA/blob", bytes: 10_000)
        try fixture.write("cache/AppA/Copy.app/Contents/Info.plist", bytes: 1_000)
        try fixture.write("cache/AppA/Copy.app/Contents/MacOS/Copy", bytes: 20_000)

        let result = try await scan(fixture, labels: ["cache": .caches])

        #expect(result.largestItems[.caches]?.map(\.size.logicalSize) == [10_000])
        #expect(result.largestItems[.apps]?.map(\.url.lastPathComponent) == ["Copy.app"])
        #expect(result.largestItems[.apps]?.first?.size.logicalSize == 21_000)
    }

    @Test func treatsAScanRootInsideAnItemAsTheItem() async throws {
        let fixture = try TemporaryDirectory()
        try fixture.write("cache/AppA/blob", bytes: 10_000)
        try fixture.write("cache/AppA/sub/more", bytes: 20_000)

        let folderLabels = [fixture.url.appending(path: "cache", directoryHint: .isDirectory): FileCategory.caches]
        let root = fixture.url.appending(path: "cache/AppA", directoryHint: .isDirectory)
        let result = try await DirectoryScanner(folderLabels: folderLabels).scan(root)

        let items = try #require(result.largestItems[.caches])
        #expect(items.count == 1)
        #expect(items.first?.kind == .folder)
        #expect(items.first?.url.path == result.root.path)
        #expect(items.first?.size.logicalSize == 30_000)
    }

    // A UI opens or reveals items by path, so a folder item must use the same
    // form of path as the files inside it.
    @Test func givesFolderItemsThePathFormOfTheirFiles() async throws {
        let fixture = try TemporaryDirectory()
        try fixture.write("cache/AppA/blob", bytes: 10_000)

        let result = try await scan(fixture, labels: ["cache": .caches])

        let folder = try #require(result.largestItems[.caches]?.first)
        let file = try #require(result.largestFiles.first { $0.url.lastPathComponent == "blob" })
        #expect(file.url.path.hasPrefix(folder.url.path + "/"))
    }

    @Test func doesNotTreatACachesFolderOutsideAppDataAsACache() async throws {
        let fixture = try TemporaryDirectory()
        try fixture.write("project/Library/Caches/blob", bytes: 4_000)

        let result = try await scan(fixture, labels: [:])

        #expect(result.categories[.other]?.logicalSize == 4_000)
        #expect(result.categories[.caches] == nil)
    }

    @Test func boundsEachCategoryListByTheLimit() async throws {
        let fixture = try TemporaryDirectory()
        for index in 0..<5 {
            try fixture.write("cache/App\(index)/blob", bytes: 10_000 * (index + 1))
            try fixture.write("clip\(index).mp4", bytes: 10_000 * (index + 1))
        }

        let folderLabels = [fixture.url.appending(path: "cache", directoryHint: .isDirectory): FileCategory.caches]
        let result = try await DirectoryScanner(largestFileLimit: 3, folderLabels: folderLabels).scan(fixture.url)

        #expect(result.largestItems[.caches]?.map(\.url.lastPathComponent) == ["App4", "App3", "App2"])
        #expect(result.largestItems[.videos]?.map(\.url.lastPathComponent) == ["clip4.mp4", "clip3.mp4", "clip2.mp4"])
    }

    // With fewer items than the limit, every counted byte appears in exactly
    // one item of its category.
    @Test func itemsAddUpToTheirCategoryTotals() async throws {
        let fixture = try TemporaryDirectory()
        try fixture.write("cache/AppA/blob", bytes: 6_000)
        try fixture.write("cache/AppA/clip.mp4", bytes: 9_000)
        try fixture.write("cache/loose", bytes: 2_000)
        try fixture.write("Tool.app/Contents/Info.plist", bytes: 1_000)
        try fixture.write("Tool.app/Contents/MacOS/Tool", bytes: 3_000)
        try fixture.write("notes", bytes: 500)
        // An untyped hard link joins the AppA item or stays a file of its own,
        // depending on which directory is merged first; the sums hold either way.
        try fixture.write("linked/shared", bytes: 7_000)
        try fixture.hardLink("linked/shared", as: "cache/AppA/shared")
        // Both names inside items: the link always joins a folder item.
        try fixture.write("cache/AppB/twin", bytes: 5_000)
        try fixture.hardLink("cache/AppB/twin", as: "cache/AppA/twin")

        let result = try await scan(fixture, labels: ["cache": .caches])

        for (category, total) in result.categories {
            let items = result.largestItems[category] ?? []
            #expect(items.reduce(0) { $0 + $1.size.logicalSize } == total.logicalSize, "\(category)")
            #expect(items.reduce(0) { $0 + $1.size.fileCount } == total.fileCount, "\(category)")
        }
    }

    private func scan(_ fixture: TemporaryDirectory, labels: [String: FileCategory]) async throws -> ScanResult {
        let folderLabels = Dictionary(uniqueKeysWithValues: labels.map { path, category in
            (fixture.url.appending(path: path, directoryHint: .isDirectory), category)
        })
        return try await DirectoryScanner(folderLabels: folderLabels).scan(fixture.url)
    }
}
