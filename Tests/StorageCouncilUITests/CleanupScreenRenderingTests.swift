import Foundation
import SwiftUI
import Testing
import StorageCouncilCleanup
@testable import StorageCouncilUI

/// Draws the cleanup sheet and settings, in light and dark appearance, to PNG
/// files for a person to look at. It checks nothing on its own. Items live in
/// a temporary fixture and move only into its fake Trash. Run with
/// `STORAGE_COUNCIL_RENDER_DIR=/some/folder swift test --filter CleanupScreenRendering`.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["STORAGE_COUNCIL_RENDER_DIR"] != nil))
struct CleanupScreenRenderingTests {
    private let output = URL(fileURLWithPath: ProcessInfo.processInfo.environment["STORAGE_COUNCIL_RENDER_DIR"] ?? "/dev/null")
    private let size = CGSize(width: 560, height: 620)

    /// Files under `allowed`, `outside` and `protected`, offered in this order.
    private func prepared(_ fixture: CleanupFixture, mover: FakeTrashMover) async throws -> CleanupModel {
        try fixture.file("allowed/export-final.mov", bytes: 900_000)
        try fixture.file("allowed/screen-recording.mov", bytes: 400_000)
        try fixture.folder("allowed/old-build")
        try fixture.file("allowed/old-build/app.zip", bytes: 1_200_000)
        try fixture.file("outside/holiday.mov", bytes: 300_000)
        try fixture.file("protected/system.log", bytes: 20_000)
        let cleanup = CleanupModel(store: InMemoryCleanupFolders([fixture.url("allowed")]), mover: mover, basePolicy: fixture.basePolicy)
        let rows: [(String, String)] = [
            ("allowed/old-build", "~/Projects"), ("allowed/old-build/app.zip", "~/Projects/old-build"), ("allowed/export-final.mov", "~/Downloads"),
            ("allowed/screen-recording.mov", "~/Desktop"), ("outside/holiday.mov", "~/Pictures"),
            ("protected/system.log", "/Library/Logs"),
        ]
        await cleanup.check(rows.map { path, location in
            CleanupCandidate(url: fixture.url(path), name: fixture.url(path).lastPathComponent, location: location)
        })
        return cleanup
    }

    @Test func confirmation() async throws {
        let fixture = try CleanupFixture()
        let cleanup = try await prepared(fixture, mover: FakeTrashMover(fixture))
        cleanup.included.remove(fixture.url("allowed/screen-recording.mov"))
        let risks: [URL: AdviceRisk] = [fixture.url("allowed/export-final.mov"): .high, fixture.url("allowed/old-build"): .low]
        try renderPNG(CleanupSheet(cleanup: cleanup) { risks[$0] }, size: size, to: output, as: "cleanup-confirm")
    }

    @Test func nothingEligible() async throws {
        let fixture = try CleanupFixture()
        let cleanup = try await prepared(fixture, mover: FakeTrashMover(fixture))
        cleanup.removeFolder(cleanup.folders[0])
        cleanup.dismiss()
        await cleanup.check([fixture.candidate("allowed/export-final.mov"), fixture.candidate("protected/system.log")])
        try renderPNG(CleanupSheet(cleanup: cleanup), size: CGSize(width: 560, height: 300), to: output, as: "cleanup-none-eligible")
    }

    @Test func result() async throws {
        let fixture = try CleanupFixture()
        let cleanup = try await prepared(fixture, mover: FakeTrashMover(fixture, failing: ["screen-recording.mov"]))
        await cleanup.confirm()
        try renderPNG(CleanupSheet(cleanup: cleanup), size: CGSize(width: 560, height: 320), to: output, as: "cleanup-result")
    }

    @Test func nothingMoved() async throws {
        let fixture = try CleanupFixture()
        let cleanup = try await prepared(fixture, mover: FakeTrashMover(fixture, unavailable: true))
        await cleanup.confirm()
        try renderPNG(CleanupSheet(cleanup: cleanup), size: CGSize(width: 560, height: 320), to: output, as: "cleanup-nothing-moved")
    }

    @Test func progress() throws {
        try renderPNG(ProgressStage(title: "Checking the selected items…", detail: "Nothing changes on disk while they are checked.", onCancel: {}),
                      size: CGSize(width: 560, height: 200), to: output, as: "cleanup-checking")
    }

    @Test func settings() throws {
        let fixture = try CleanupFixture()
        let empty = CleanupModel(store: InMemoryCleanupFolders(), mover: FakeTrashMover(fixture), basePolicy: fixture.basePolicy)
        try renderPNG(CleanupSettingsView(cleanup: empty), size: CGSize(width: 520, height: 300), to: output, as: "cleanup-settings-empty")
        let filled = CleanupModel(store: InMemoryCleanupFolders([fixture.url("allowed"), fixture.url("outside")]), mover: FakeTrashMover(fixture), basePolicy: fixture.basePolicy)
        try renderPNG(CleanupSettingsView(cleanup: filled), size: CGSize(width: 520, height: 340), to: output, as: "cleanup-settings")
    }
}
