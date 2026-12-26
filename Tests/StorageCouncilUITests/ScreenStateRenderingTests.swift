import AppKit
import Foundation
import SwiftUI
import Testing
@testable import StorageCouncilCore
@testable import StorageCouncilUI

/// Draws the window in its empty and error states, and the scanning view, in
/// light and dark appearance, to PNG files for a person to look at. It checks
/// nothing on its own and overwrites files of the same names. The error state
/// is hard to reach in the app, whose scan of the Data volume rarely fails.
/// The sidebar list does not draw offscreen, so only the detail column shows.
/// The empty state reads the Data volume's capacity, as the app does. Run with
/// `STORAGE_COUNCIL_RENDER_DIR=/some/folder swift test --filter ScreenStateRendering`.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["STORAGE_COUNCIL_RENDER_DIR"] != nil))
struct ScreenStateRenderingTests {
    private let output = URL(fileURLWithPath: ProcessInfo.processInfo.environment["STORAGE_COUNCIL_RENDER_DIR"] ?? "/dev/null")

    @Test func empty() throws {
        try render(ScanModel(), as: "empty")
    }

    @Test func error() async throws {
        let missing = FileManager.default.temporaryDirectory
            .appending(path: "StorageCouncilTests-missing-\(UUID().uuidString)", directoryHint: .isDirectory)
        let model = ScanModel(root: missing, scanner: DirectoryScanner(folderLabels: [:]))
        await model.scan()
        guard case .failed = model.phase else {
            Issue.record("Expected a failure, got \(model.phase)")
            return
        }
        try render(model, as: "error")
    }

    @Test func scanning() throws {
        try render(ScanningView(progress: nil), as: "scanning-starting")
        let progress = ScanProgress(directoriesScanned: 1_204, filesFound: 48_312, allocatedSizeFound: 12_884_901_888, issueCount: 3,
                                    currentDirectory: URL(fileURLWithPath: "/Users/example/Library/Caches/com.example.app/data"))
        try render(ScanningView(progress: progress), as: "scanning-progress")
    }

    @Test func sidebarParts() throws {
        let unmeasured = UnmeasuredCounts(protectedByMacOS: 65, unreadable: 173, cloudOnly: 2)
        try renderPNG(UnmeasuredDetails(unmeasured: unmeasured) {}, size: CGSize(width: 360, height: 520), to: output, as: "not-measured")
        try renderPNG(SidebarFooter(unmeasured: unmeasured, settings: SettingsPresenter()), size: CGSize(width: 220, height: 60), to: output, as: "sidebar-footer")
        try renderPNG(Image(nsImage: MenuBarGlyph.image).scaleEffect(4), size: CGSize(width: 120, height: 100), to: output, as: "menu-bar-glyph")
    }

    private func render(_ model: ScanModel, as name: String) throws {
        try render(ContentView(model: model), as: name)
    }

    private func render(_ view: some View, as name: String) throws {
        try renderPNG(view, size: CGSize(width: 900, height: 520), to: output, as: name)
    }
}
