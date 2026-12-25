import AppKit
import Foundation
import Synchronization
import Testing
import StorageCouncilAlerts
@testable import StorageCouncilCore
@testable import StorageCouncilUI

@MainActor
@Suite struct AlertsModelTests {
    private func model(_ capacity: FakeCapacity, poster: FakeNotificationPoster = FakeNotificationPoster(),
                       store: InMemoryAlertPreferences = InMemoryAlertPreferences(),
                       interval: Duration = .seconds(3600)) -> AlertsModel {
        AlertsModel(reader: { try capacity.read() }, poster: poster, store: store, interval: interval)
    }

    @Test func readsSpaceButStaysQuietUntilNotificationsAreTurnedOn() async {
        let capacity = FakeCapacity()
        capacity.set(availableGB: 5)
        let poster = FakeNotificationPoster()
        let alerts = model(capacity, poster: poster)

        await alerts.check()

        #expect(alerts.latest?.availableBytes == 5_000_000_000)
        #expect(poster.posts.isEmpty)
        #expect(!alerts.notifies)
    }

    @Test func notifiesOncePerLevelAndAgainOnlyAfterSpaceRecovers() async {
        let capacity = FakeCapacity()
        capacity.set(availableGB: 50)
        let poster = FakeNotificationPoster()
        let alerts = model(capacity, poster: poster)
        await alerts.setNotifies(true)
        #expect(poster.posts.isEmpty)

        capacity.set(availableGB: 19)
        await alerts.check()
        await alerts.check()
        capacity.set(availableGB: 9)
        await alerts.check()
        await alerts.check()
        capacity.set(availableGB: 11)
        await alerts.check()
        capacity.set(availableGB: 23)
        await alerts.check()
        capacity.set(availableGB: 19)
        await alerts.check()

        #expect(poster.posts.map(\.title) == ["Disk space is low", "Disk space is very low", "Disk space is low"])
        #expect(poster.posts.allSatisfy { $0.identifier == AlertsModel.notificationIdentifier })
        #expect(poster.posts[0].body == "19 GB available on Macintosh HD. Open Storage Council to see what uses the space.")
    }

    @Test func turningNotificationsOnNotifiesALimitAlreadyCrossed() async {
        let capacity = FakeCapacity()
        capacity.set(availableGB: 8)
        let poster = FakeNotificationPoster()
        let alerts = model(capacity, poster: poster)

        await alerts.setNotifies(true)

        #expect(alerts.notifies)
        #expect(alerts.authorization == .allowed)
        #expect(poster.posts.map(\.title) == ["Disk space is very low"])
    }

    @Test func staysOffWhenPermissionIsRefused() async {
        let capacity = FakeCapacity()
        capacity.set(availableGB: 8)
        let poster = FakeNotificationPoster(grants: false)
        let store = InMemoryAlertPreferences()
        let alerts = model(capacity, poster: poster, store: store)

        await alerts.setNotifies(true)
        await alerts.check()

        #expect(!alerts.notifies)
        #expect(alerts.authorization == .denied)
        #expect(poster.posts.isEmpty)
        #expect(!store.saved.notifies)
    }

    @Test func aRestartDoesNotRepeatANotification() async {
        let capacity = FakeCapacity()
        capacity.set(availableGB: 15)
        let store = InMemoryAlertPreferences()
        let first = FakeNotificationPoster()
        await model(capacity, poster: first, store: store).setNotifies(true)

        let second = FakeNotificationPoster(status: .allowed)
        let relaunched = model(capacity, poster: second, store: store)
        await relaunched.check()

        #expect(first.posts.count == 1)
        #expect(relaunched.notifies)
        #expect(second.posts.isEmpty)
    }

    @Test func turningNotificationsBackOnNotifiesOnceAgain() async {
        let capacity = FakeCapacity()
        capacity.set(availableGB: 15)
        let poster = FakeNotificationPoster()
        let alerts = model(capacity, poster: poster)
        await alerts.setNotifies(true)

        await alerts.setNotifies(false)
        await alerts.check()
        await alerts.setNotifies(true)

        #expect(poster.posts.count == 2)
    }

    @Test func overlappingChecksNotifyOnceAndKeepTheNewestReading() async {
        let calls = Mutex(0)
        let poster = FakeNotificationPoster(status: .allowed)
        let alerts = AlertsModel(reader: {
            let call = calls.withLock { $0 += 1; return $0 }
            // The first read, started first, answers last with an older figure.
            if call == 2 { try await Task.sleep(for: .milliseconds(100)) }
            let gigabytes: Int64 = call == 2 ? 15 : 14
            return CapacitySample(volumeName: "Macintosh HD", totalBytes: 1_000_000_000_000,
                                  availableBytes: gigabytes * 1_000_000_000, date: .now)
        }, poster: poster, store: InMemoryAlertPreferences(), interval: .seconds(3600))
        await alerts.setNotifies(true)
        #expect(poster.posts.count == 1)

        async let slow: Void = alerts.check()
        async let fast: Void = alerts.check()
        _ = await (slow, fast)

        #expect(poster.posts.count == 1)
        #expect(alerts.latest?.availableBytes == 14_000_000_000)
    }

    @Test func aLimitCrossedWhilePermissionIsRevokedIsNotifiedOnceAllowedAgain() async {
        let capacity = FakeCapacity()
        capacity.set(availableGB: 50)
        let poster = FakeNotificationPoster()
        let store = InMemoryAlertPreferences()
        let alerts = model(capacity, poster: poster, store: store)
        await alerts.setNotifies(true)

        poster.setAuthorization(.denied)
        capacity.set(availableGB: 15)
        await alerts.check()
        #expect(poster.posts.isEmpty)
        #expect(store.saved.state == AlertState())
        #expect(alerts.authorization == .denied)

        poster.setAuthorization(.allowed)
        await alerts.check()
        #expect(poster.posts.map(\.title) == ["Disk space is low"])
    }

    @Test func aMissingFinderFigureOrAFailedReadChangesNothing() async {
        let capacity = FakeCapacity()
        capacity.set(availableGB: 50)
        let poster = FakeNotificationPoster()
        let store = InMemoryAlertPreferences()
        let alerts = model(capacity, poster: poster, store: store)
        await alerts.setNotifies(true)

        capacity.set(availableGB: nil)
        await alerts.check()
        #expect(alerts.latest?.availableBytes == nil)
        capacity.fail()
        await alerts.check()

        #expect(alerts.readFailure == "The volume did not answer.")
        #expect(alerts.latest != nil)
        #expect(poster.posts.isEmpty)
        #expect(store.saved.state == AlertState())
    }

    @Test func aFailedPostIsReportedAndTriedAgainAtTheNextCheck() async {
        let capacity = FakeCapacity()
        capacity.set(availableGB: 5)
        let poster = FakeNotificationPoster(failure: FakeCapacity.ReadFailure())
        let store = InMemoryAlertPreferences()
        let alerts = model(capacity, poster: poster, store: store)

        await alerts.setNotifies(true)
        #expect(alerts.postFailure == "The volume did not answer.")
        #expect(store.saved.state == AlertState())

        poster.setFailure(nil)
        await alerts.check()
        #expect(poster.posts.map(\.title) == ["Disk space is very low"])
        #expect(alerts.postFailure == nil)
    }

    @Test func aPermissionRequestThatFailsIsNotShownAsARefusal() async {
        let poster = FakeNotificationPoster(requestFailure: FakeCapacity.ReadFailure())
        let alerts = model(FakeCapacity(), poster: poster)

        await alerts.setNotifies(true)

        #expect(alerts.permissionFailure == "The volume did not answer.")
        #expect(alerts.authorization == .notDetermined)
        #expect(!alerts.notifies)
        #expect(!alerts.isRequesting)
    }

    @Test func aCheckDuringAPostInFlightDoesNotNotifyAgain() async throws {
        let capacity = FakeCapacity()
        capacity.set(availableGB: 50)
        let poster = FakeNotificationPoster(delay: .milliseconds(150))
        let alerts = model(capacity, poster: poster)
        await alerts.setNotifies(true)

        capacity.set(availableGB: 15)
        let first = Task { await alerts.check() }
        try await waitUntil { poster.postAttempts == 1 }
        await alerts.check()
        await first.value

        #expect(poster.postAttempts == 1)
        #expect(poster.posts.count == 1)
    }

    @Test func checksOnAScheduleAndOnWakeUntilStopped() async throws {
        let capacity = FakeCapacity()
        capacity.set(availableGB: 50)
        let alerts = model(capacity, interval: .milliseconds(20))

        alerts.start()
        alerts.start()
        try await waitUntil { capacity.reads >= 3 }
        alerts.stop()
        #expect(!alerts.isRunning)
        try await Task.sleep(for: .milliseconds(80))
        let stopped = capacity.reads
        try await Task.sleep(for: .milliseconds(80))
        #expect(capacity.reads == stopped)

        let slow = model(capacity, interval: .seconds(3600))
        slow.start()
        try await waitUntil { capacity.reads == stopped + 1 }
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        try await waitUntil { capacity.reads == stopped + 2 }
        slow.stop()
    }

    @Test func picksUpPermissionChangedInSystemSettings() async {
        let poster = FakeNotificationPoster(status: .allowed)
        let alerts = model(FakeCapacity(), poster: poster)

        poster.setAuthorization(.denied)
        await alerts.refreshAuthorization()

        #expect(alerts.authorization == .denied)
    }

    @Test func menuLinesDescribeSpaceAndTheLastScan() {
        let sample = CapacitySample(volumeName: "Macintosh HD", totalBytes: 1_000_000_000_000, availableBytes: 120_400_000_000, date: .now)
        #expect(MenuBarMenu.spaceLine(sample) == "120.4 GB available of 1 TB")
        #expect(MenuBarMenu.spaceLine(nil) == "Reading disk space…")
        #expect(MenuBarMenu.spaceLine(nil, failure: "The volume did not answer.") == "Free space could not be read")
        #expect(MenuBarMenu.spaceLine(sample, failure: "The volume did not answer.").hasPrefix("120.4 GB available of 1 TB at "))
        let unreported = CapacitySample(volumeName: "Macintosh HD", totalBytes: 1_000_000_000_000, availableBytes: nil, date: .now)
        #expect(MenuBarMenu.spaceLine(unreported) == "Free space not reported for Macintosh HD")
        #expect(MenuBarMenu.lastScanLine(nil, size: nil) == "Not scanned yet")
        #expect(MenuBarMenu.lastScanLine(.now, size: 4_100_000_000).hasSuffix(", 4.1 GB on disk"))
    }
}

@MainActor
@Suite struct LoginItemModelTests {
    @Test func registersAndRemovesTheLoginItem() {
        let service = FakeLoginItem()
        let login = LoginItemModel(service: service)
        #expect(!login.isOn)

        login.setOn(true)
        #expect(login.status == .enabled)
        #expect(login.isOn)
        login.setOn(false)
        #expect(login.status == .notRegistered)
    }

    @Test func showsAChangeMadeInSystemSettings() {
        let service = FakeLoginItem(.enabled)
        let login = LoginItemModel(service: service)

        service.setStatus(.requiresApproval)
        login.refresh()

        #expect(login.status == .requiresApproval)
        #expect(login.isOn)
    }

    @Test func reportsAFailureAndKeepsTheSystemState() {
        let login = LoginItemModel(service: FakeLoginItem(.notRegistered, failure: CocoaError(.fileWriteNoPermission)))

        login.setOn(true)

        #expect(login.failure != nil)
        #expect(login.status == .notRegistered)
        #expect(!login.isOn)
    }

    @Test func theWindowOpenerWaitsForItsAction() {
        let opener = MainWindowOpener()
        var opened = 0

        opener.open()
        #expect(opened == 0)
        opener.register { opened += 1 }
        #expect(opened == 1)
        opener.open()
        #expect(opened == 2)
    }
}

@MainActor
@Suite struct HistoryModelTests {
    private func scan(_ fixture: CleanupFixture) async throws -> ScanResult {
        try await DirectoryScanner().scan(fixture.url("allowed")) { _ in }
    }

    @Test func recordsFinishedScansAndShowsTheChange() async throws {
        let fixture = try CleanupFixture()
        let history = HistoryModel(folder: try fixture.folder("history"))
        try fixture.file("allowed/a.mov", bytes: 100_000)
        let first = try await scan(fixture)
        await history.record(first, date: Date(timeIntervalSince1970: 1_800_000_000))
        try fixture.file("allowed/b.pdf", bytes: 300_000)
        let second = try await scan(fixture)
        await history.record(second, date: Date(timeIntervalSince1970: 1_800_086_400))

        let reloaded = HistoryModel(folder: fixture.url("history"))
        await reloaded.load()

        #expect(reloaded.records.count == 2)
        let rows = reloaded.rows
        #expect(rows.map(\.record.date) == [Date(timeIntervalSince1970: 1_800_086_400), Date(timeIntervalSince1970: 1_800_000_000)])
        #expect(rows[0].change == second.totalAllocatedSize - first.totalAllocatedSize)
        #expect(rows[1].change == nil)
        #expect(rows[0].record.totals.fileCount == 2)
        let documents = try #require(rows[0].categoryChanges.first { $0.key == FileCategory.documents.rawValue })
        #expect(documents.title == FileCategory.documents.title)
        #expect(documents.change == documents.size)
        #expect(rows[0].categoryChanges.first?.key == FileCategory.documents.rawValue)
        #expect(reloaded.lastRecord?.date == Date(timeIntervalSince1970: 1_800_086_400))
    }

    @Test func startsAgainFromADamagedFileAndSaysSo() async throws {
        let fixture = try CleanupFixture()
        let folder = try fixture.folder("history")
        try fixture.file("history/scan-history.json", bytes: 10)
        let history = HistoryModel(folder: folder)

        await history.load()
        #expect(history.loadFailure == "The history file could not be read.")
        try fixture.file("allowed/a.mov")
        await history.record(try await scan(fixture))

        #expect(history.records.count == 1)
        #expect(history.loadFailure == nil)
        let copy = try #require(history.damagedCopy)
        try requireInside(copy, folder)
    }

    @Test func keepsTheMostRecentScanFirstForUnknownCategories() {
        let older = ScanRecord(date: .distantPast, totals: .init(fileCount: 1, logicalSize: 1, allocatedSize: 10),
                               categories: ["future-kind": .init(fileCount: 1, logicalSize: 1, allocatedSize: 10)])
        let newer = ScanRecord(date: .now, totals: .init(fileCount: 1, logicalSize: 1, allocatedSize: 4),
                               categories: [FileCategory.videos.rawValue: .init(fileCount: 1, logicalSize: 1, allocatedSize: 4)])
        let row = HistoryRow(record: newer, previous: older)

        #expect(row.change == -6)
        #expect(row.categoryChanges.map(\.title) == ["future-kind", FileCategory.videos.title])
        #expect(row.categoryChanges.map(\.change) == [-10, 4])
        #expect(formattedChange(-6_000_000_000) == "−6 GB")
        #expect(formattedChange(0) == "No change")
    }

    @Test func equalChangesKeepAStableOrder() {
        let sizes: ScanRecord.Totals = .init(fileCount: 1, logicalSize: 1, allocatedSize: 5)
        let record = ScanRecord(date: .now, totals: sizes, categories: ["b": sizes, "a": sizes, "c": .init(fileCount: 1, logicalSize: 1, allocatedSize: 9)])
        let row = HistoryRow(record: record, previous: nil)

        #expect(row.categoryChanges.map(\.key) == ["c", "a", "b"])
    }

    @Test func saysSoWhenAScanCannotBeSaved() async throws {
        let fixture = try CleanupFixture()
        let folder = try fixture.folder("history")
        _ = try fixture.folder("history/scan-history.json")
        try fixture.file("allowed/a.mov")
        let history = HistoryModel(folder: folder)

        await history.record(try await scan(fixture))

        #expect(history.saveFailure != nil)
        #expect(history.records.isEmpty)
    }

    @Test func aFailedScanIsNotAdded() async throws {
        let fixture = try CleanupFixture()
        let history = HistoryModel(folder: try fixture.folder("history"))
        let model = ScanModel(root: fixture.url("allowed/missing"), scanner: DirectoryScanner(), history: history)

        await model.scan()

        guard case .failed = model.phase else {
            Issue.record("Expected a failure, got \(model.phase)")
            return
        }
        #expect(model.historyTask == nil)
    }

    @Test func aFinishedScanIsAddedToTheHistory() async throws {
        let fixture = try CleanupFixture()
        try fixture.file("allowed/a.mov")
        let history = HistoryModel(folder: try fixture.folder("history"))
        let model = ScanModel(root: fixture.url("allowed"), scanner: DirectoryScanner(), history: history)

        await model.scan()
        await model.historyTask?.value

        #expect(history.records.count == 1)
        #expect(history.lastRecord?.totals.allocatedSize == model.result?.totalAllocatedSize)
    }

    @Test func aCancelledScanIsNotAdded() async throws {
        let fixture = try CleanupFixture()
        try fixture.file("allowed/a.mov")
        let history = HistoryModel(folder: try fixture.folder("history"))
        let model = ScanModel(root: fixture.url("allowed"), scanner: DirectoryScanner(), history: history)

        let scan = Task { await model.scan() }
        scan.cancel()
        await scan.value

        #expect(model.phase == .cancelled)
        #expect(model.historyTask == nil)
        await history.load()
        #expect(history.records.isEmpty)
    }
}
