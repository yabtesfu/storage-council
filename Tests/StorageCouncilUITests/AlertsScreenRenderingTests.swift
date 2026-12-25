import Foundation
import SwiftUI
import Testing
import StorageCouncilAlerts
@testable import StorageCouncilCore
@testable import StorageCouncilUI

/// Draws the History window and the General settings, in light and dark
/// appearance, to PNG files for a person to look at. It checks nothing on its
/// own. History lives in a temporary fixture; notifications and the login item
/// are fakes. Run with
/// `STORAGE_COUNCIL_RENDER_DIR=/some/folder swift test --filter AlertsScreenRendering`.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["STORAGE_COUNCIL_RENDER_DIR"] != nil))
struct AlertsScreenRenderingTests {
    private let output = URL(fileURLWithPath: ProcessInfo.processInfo.environment["STORAGE_COUNCIL_RENDER_DIR"] ?? "/dev/null")

    private static func totals(_ gigabytes: Double, files: Int) -> ScanRecord.Totals {
        let bytes = Int64(gigabytes * 1_000_000_000)
        return .init(fileCount: files, logicalSize: bytes, allocatedSize: bytes)
    }

    private static func record(daysAgo: Double, total: Double, videos: Double, developer: Double, caches: Double) -> ScanRecord {
        ScanRecord(
            date: Date(timeIntervalSinceNow: -daysAgo * 86_400),
            totals: totals(total, files: Int(total * 4_000)),
            categories: [
                FileCategory.videos.rawValue: totals(videos, files: 300),
                FileCategory.developerFiles.rawValue: totals(developer, files: 400_000),
                FileCategory.caches.rawValue: totals(caches, files: 90_000),
                FileCategory.other.rawValue: totals(total - videos - developer - caches, files: 200_000),
            ])
    }

    @Test func history() async throws {
        let fixture = try CleanupFixture()
        let folder = try fixture.folder("history")
        let store = ScanHistoryStore(folder: folder)
        for record in [
            Self.record(daysAgo: 30, total: 402, videos: 120, developer: 88, caches: 21),
            Self.record(daysAgo: 9, total: 431.5, videos: 121, developer: 109, caches: 26),
            Self.record(daysAgo: 0.2, total: 418.2, videos: 121, developer: 96, caches: 25.5),
        ] {
            try await store.append(record)
        }
        let history = HistoryModel(folder: folder)
        await history.load()
        try renderPNG(HistoryView(history: history, selection: history.rows.first?.id), size: CGSize(width: 760, height: 360), to: output, as: "history")
        try renderPNG(HistoryView(history: HistoryModel(folder: try fixture.folder("empty"))), size: CGSize(width: 640, height: 300), to: output, as: "history-empty")
    }

    @Test func generalSettings() async throws {
        let capacity = FakeCapacity()
        capacity.set(availableGB: 120)
        let alerts = AlertsModel(reader: { try capacity.read() }, poster: FakeNotificationPoster(), store: InMemoryAlertPreferences())
        await alerts.setNotifies(true)
        let login = LoginItemModel(service: FakeLoginItem(.enabled))
        try renderPNG(GeneralSettingsView(alerts: alerts, loginItem: login), size: CGSize(width: 520, height: 420), to: output, as: "settings-general")

        let refused = AlertsModel(reader: { try capacity.read() }, poster: FakeNotificationPoster(grants: false), store: InMemoryAlertPreferences())
        await refused.setNotifies(true)
        let held = LoginItemModel(service: FakeLoginItem(.requiresApproval))
        try renderPNG(GeneralSettingsView(alerts: refused, loginItem: held), size: CGSize(width: 520, height: 460), to: output, as: "settings-general-problems")
    }
}
