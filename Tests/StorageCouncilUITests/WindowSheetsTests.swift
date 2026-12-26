import Foundation
import SwiftUI
import Testing
@testable import StorageCouncilUI

/// Which sheet the main window shows. Items live in a temporary fixture.
@MainActor
@Suite struct WindowSheetsTests {
    private func shown(_ model: ScanModel, _ settings: SettingsPresenter?) -> String? {
        WindowSheets.current(model: model, settings: settings)?.id
    }

    @Test func settingsOpenAndClose() {
        let model = ScanModel()
        let settings = SettingsPresenter()
        #expect(shown(model, settings) == nil)
        settings.show(.advisor)
        #expect(shown(model, settings) == "settings")
        #expect(settings.pane == .advisor)
        settings.close()
        #expect(shown(model, settings) == nil)
        // Without a pane, the one open last returns.
        settings.show()
        #expect(settings.pane == .advisor)
    }

    @Test func settingsWaitForTheCleanupSheet() async throws {
        let fixture = try CleanupFixture()
        try fixture.file("allowed/clip.mov", bytes: 1_000)
        let cleanup = CleanupModel(store: InMemoryCleanupFolders([fixture.url("allowed")]), mover: FakeTrashMover(fixture), basePolicy: fixture.basePolicy)
        let model = ScanModel(cleanup: cleanup)
        let settings = SettingsPresenter()
        await cleanup.check([fixture.candidate("allowed/clip.mov")])
        #expect(shown(model, settings) == "cleanup")
        settings.show(.cleanup)
        #expect(shown(model, settings) == "cleanup")
        cleanup.dismiss()
        #expect(shown(model, settings) == "settings")
    }

    @Test func settingsWaitForTheSendSheet() async throws {
        let advisor = AdvisorModel(engine: FakeAdviceEngine(), keyStore: FakeKeyStore(saved: [.anthropic]), preferencesStore: InMemoryPreferences())
        let model = ScanModel(advisor: advisor)
        let settings = SettingsPresenter()
        settings.show()
        advisor.prepareRequest(for: [AdviceSubject(url: URL(fileURLWithPath: "/data/a.mov"), isFolder: false, sizeBytes: 1, categoryName: "Videos")])
        let request = try #require(advisor.pendingRequest)
        #expect(shown(model, settings) == "request \(request.id)")
        advisor.cancelRequest()
        #expect(shown(model, settings) == "settings")
    }

    @Test func openingFromTheMenuBarOpensTheMainWindowToo() {
        let opener = MainWindowOpener()
        var opened = 0
        opener.register { opened += 1 }
        let settings = SettingsPresenter()
        settings.show(in: opener, of: ScanModel())
        #expect(opened == 1)
        #expect(settings.isRequested)
    }

    /// Settings must not open by itself once an unrelated sheet closes.
    @Test func openingBehindAnotherSheetOnlyBringsTheWindowForward() {
        let advisor = AdvisorModel(engine: FakeAdviceEngine(), keyStore: FakeKeyStore(), preferencesStore: InMemoryPreferences())
        advisor.prepareRequest(for: [AdviceSubject(url: URL(fileURLWithPath: "/data/a.mov"), isFolder: false, sizeBytes: 1, categoryName: "Videos")])
        let opener = MainWindowOpener()
        var opened = 0
        opener.register { opened += 1 }
        let settings = SettingsPresenter()
        settings.show(in: opener, of: ScanModel(advisor: advisor))
        #expect(opened == 1)
        #expect(!settings.isRequested)
    }

    @Test func openingBehindAnAlertDoesNotQueueSettings() {
        let advisor = AdvisorModel(engine: FakeAdviceEngine(prepareFailure: .tooManyItems(limit: 50)), keyStore: FakeKeyStore(), preferencesStore: InMemoryPreferences())
        advisor.prepareRequest(for: [AdviceSubject(url: URL(fileURLWithPath: "/data/a.mov"), isFolder: false, sizeBytes: 1, categoryName: "Videos")])
        #expect(advisor.prepareFailure != nil)
        let settings = SettingsPresenter()
        settings.show(in: MainWindowOpener(), of: ScanModel(advisor: advisor))
        #expect(!settings.isRequested)
    }

    @Test func hidingTheSortedColumnSortsBySizeAgain() {
        let bySize = [KeyPathComparator(\ItemRow.size, order: .reverse)]
        let byFolder = [KeyPathComparator(\ItemRow.location, comparator: String.StandardComparator.localizedStandard)]
        let byRisk = [KeyPathComparator(\ItemRow.riskRank)]
        let model = ScanModel()

        model.itemColumns[visibility: "folder"] = .visible
        model.itemSortOrder = byFolder
        // Hiding another column keeps the sort.
        model.itemColumns[visibility: "risk"] = .hidden
        #expect(model.itemSortOrder == byFolder)
        model.itemColumns[visibility: "folder"] = .hidden
        #expect(model.itemSortOrder == bySize)

        model.itemColumns[visibility: "risk"] = .visible
        model.itemSortOrder = byRisk
        model.itemColumns[visibility: "risk"] = .hidden
        #expect(model.itemSortOrder == bySize)
    }

    @Test func unmeasuredTotalCountsEveryKind() {
        #expect(UnmeasuredCounts(protectedByMacOS: 65, unreadable: 173, cloudOnly: 2).total == 240)
    }
}
