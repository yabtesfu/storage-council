import Foundation
import SwiftUI
import Testing
@testable import StorageCouncilCore
@testable import StorageCouncilUI

/// Draws the advisor screens with sample advice, in light and dark
/// appearance, to PNG files for a person to look at. It checks nothing on its
/// own, uses the fake engine and key store, and overwrites files of the same
/// names. Run with
/// `STORAGE_COUNCIL_RENDER_DIR=/some/folder swift test --filter AdvisorScreenRendering`.
@MainActor
// Serialized: each drawing holds the main actor for a second, which would
// run out the time another test waits for an answer.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["STORAGE_COUNCIL_RENDER_DIR"] != nil))
struct AdvisorScreenRenderingTests {
    private let output = URL(fileURLWithPath: ProcessInfo.processInfo.environment["STORAGE_COUNCIL_RENDER_DIR"] ?? "/dev/null")

    private let items = [
        Self.item("/Users/example/Library/Developer/Xcode/DerivedData", gigabytes: 38, folder: true),
        Self.item("/Users/example/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw", gigabytes: 64),
        Self.item("/Users/example/.ollama/models", gigabytes: 21, folder: true),
        Self.item("/Users/example/Library/Caches/Homebrew", gigabytes: 6, folder: true),
        Self.item("/Users/example/Projects/site/.git", gigabytes: 2, folder: true),
        Self.item("/Users/example/Downloads/export-final.mov", gigabytes: 4),
    ]

    private let engine = FakeAdviceEngine(
        rules: ["DerivedData": .low, "Docker.raw": .high, "models": .medium, "Homebrew": .low, ".git": .high],
        answers: ["DerivedData": .medium, "export-final.mov": .high],
        privateNames: ["Docker.raw"],
        rowsPerPart: 2,
        projects: [".git": AdviceProject(name: "site", isOnGitHub: true, lastActivity: Date(), mayHaveUnpushedCommits: true)],
        descriptions: ["DerivedData": "Build products that Xcode makes from your projects",
                       "export-final.mov": "A video exported from an editing app"])

    private func advisor(keys: FakeKeyStore = FakeKeyStore(saved: [.anthropic])) async -> AdvisorModel {
        let model = AdvisorModel(engine: engine, keyStore: keys, preferencesStore: InMemoryPreferences(), highlightDuration: .seconds(60))
        model.checkBuiltIn(items.map { ItemRow.subject(for: $0, categoryName: "Developer files") })
        await model.refreshKeyStatus()
        return model
    }

    private func answered() async throws -> AdvisorModel {
        let model = await advisor()
        model.prepareRequest(for: items.map { ItemRow.subject(for: $0, categoryName: "Developer files") })
        model.sendPending()
        try await waitUntil { model.pendingRequest == nil }
        return model
    }

    private func rows(_ advisor: AdvisorModel) -> [ItemRow] {
        ItemRow.sorted(items.map { ItemRow($0, advice: advisor.advice[$0.url]) }, by: [KeyPathComparator(\ItemRow.size, order: .reverse)])
    }

    private func summary(_ rows: [ItemRow]) -> RiskSummary {
        var summary = RiskSummary()
        for row in rows {
            if let risk = row.risk { summary.bytes[risk, default: 0] += row.size } else { summary.notJudged += row.size }
        }
        return summary
    }

    private func window(_ advisor: AdvisorModel, selected: Int, systemItems: Int = 0) -> some View {
        let rows = rows(advisor)
        var result = ScanResult(root: URL(fileURLWithPath: "/System/Volumes/Data"))
        result.largestItems[.developerFiles] = items
        var total = SizeTotal()
        total.add(logical: 160_000_000_000, allocated: 160_000_000_000)
        result.categories[.developerFiles] = total
        return HStack(spacing: 0) {
            VStack(spacing: 0) {
                AnalysisStatus(advisor: advisor)
                CategoryDetail(category: .developerFiles, result: result, rows: rows, selection: .constant([rows[selected].id]),
                               sortOrder: .constant([KeyPathComparator(\ItemRow.size, order: .reverse)]),
                               advisor: advisor, riskSummary: summary(rows), systemItemCount: systemItems)
            }
            Divider()
            AdviceInspector(advisor: advisor, rows: [rows[selected]], categoryName: "Developer files")
                .frame(width: 290)
        }
    }

    @Test func tableAndInspector() async throws {
        let builtInOnly = await advisor()
        try renderPNG(window(builtInOnly, selected: 1), size: CGSize(width: 1100, height: 560), to: output, as: "advice-built-in")

        let model = try await answered()
        // DerivedData: the rule says low impact, the answer says medium.
        try renderPNG(window(model, selected: 1), size: CGSize(width: 1100, height: 560), to: output, as: "advice-disagree")
        try renderPNG(window(model, selected: 3), size: CGSize(width: 1100, height: 560), to: output, as: "advice-answer-only")

        // DerivedData grew after the answer: the earlier medium still outranks the low rule.
        var grown = ItemRow.subject(for: items[0], categoryName: "Developer files")
        grown.sizeBytes += 1_000_000_000
        model.resultReplaced()
        model.checkBuiltIn([grown])
        try renderPNG(window(model, selected: 1), size: CGSize(width: 1100, height: 640), to: output, as: "advice-outdated")
    }

    /// The detail area of a 1000 point wide window: 750 beside the sidebar.
    @Test func analysisInTheSmallestWindow() async throws {
        let size = CGSize(width: 750, height: 528)
        let subjects = items.map { ItemRow.subject(for: $0, categoryName: "Developer files") }
        let finished = await advisor()
        await finished.prepareAnalysis(for: subjects)
        let request = try #require(finished.pendingRequest)
        try renderPNG(SendConfirmationSheet(advisor: finished, request: request), size: CGSize(width: 640, height: 780), to: output, as: "analysis-sheet")
        finished.usePrompt(String(repeating: "x", count: FakeAdviceEngine.promptLimit + 1))
        try renderPNG(SendConfirmationSheet(advisor: finished, request: request), size: CGSize(width: 640, height: 780), to: output, as: "analysis-sheet-long-prompt")
        finished.useSuggestedPrompt()
        finished.sendPending()
        try await waitUntil { finished.analysis?.phase == .finished }
        let project = try #require(rows(finished).firstIndex { $0.name == ".git" })
        try renderPNG(window(finished, selected: project, systemItems: 12), size: size, to: output, as: "analysis-finished")

        let running = AdvisorModel(engine: FakeAdviceEngine(waitsForCancellation: true), keyStore: FakeKeyStore(saved: [.anthropic]),
                                   preferencesStore: InMemoryPreferences())
        await running.refreshKeyStatus()
        await running.prepareAnalysis(for: subjects)
        running.sendPending()
        try renderPNG(window(running, selected: 0, systemItems: 1), size: size, to: output, as: "analysis-running")
        running.stopAnalysis()
    }

    @Test func onlySystemItems() async throws {
        let result = ScanResult(root: URL(fileURLWithPath: "/System/Volumes/Data"))
        let view = CategoryDetail(category: .systemFiles, result: result, rows: [], selection: .constant([]),
                                  sortOrder: .constant([]), advisor: await advisor(), systemItemCount: 100)
        try renderPNG(view, size: CGSize(width: 750, height: 528), to: output, as: "only-system-files")
    }

    @Test func inspectorStates() async throws {
        let failing = AdvisorModel(engine: FakeAdviceEngine(sendFailure: .failed("The Mac is offline.")), keyStore: FakeKeyStore(saved: [.anthropic]),
                                   preferencesStore: InMemoryPreferences())
        await failing.refreshKeyStatus()
        let row = ItemRow(items[5])
        failing.prepareRequest(for: [row.subject(categoryName: "Videos")])
        failing.sendPending()
        try await waitUntil { failing.sendState != .sending }
        failing.cancelRequest()
        try renderPNG(AdviceInspector(advisor: failing, rows: [row], categoryName: "Videos"), size: CGSize(width: 330, height: 420), to: output, as: "inspector-error")

        let waiting = AdvisorModel(engine: FakeAdviceEngine(waitsForCancellation: true), keyStore: FakeKeyStore(saved: [.anthropic]),
                                   preferencesStore: InMemoryPreferences())
        await waiting.refreshKeyStatus()
        waiting.prepareRequest(for: [row.subject(categoryName: "Videos")])
        waiting.sendPending()
        try renderPNG(AdviceInspector(advisor: waiting, rows: [row], categoryName: "Videos"), size: CGSize(width: 330, height: 420), to: output, as: "inspector-waiting")
        waiting.cancelRequest()

        let noKey = await advisor(keys: FakeKeyStore())
        try renderPNG(AdviceInspector(advisor: noKey, rows: [row], categoryName: "Videos"), size: CGSize(width: 330, height: 420), to: output, as: "inspector-no-key")

        let model = await advisor()
        try renderPNG(AdviceInspector(advisor: model, rows: rows(model), categoryName: "Developer files"), size: CGSize(width: 330, height: 420), to: output, as: "inspector-several")
    }

    @Test func confirmationSheet() async throws {
        let model = await advisor()
        model.prepareRequest(for: items.map { ItemRow.subject(for: $0, categoryName: "Developer files") })
        let request = try #require(model.pendingRequest)
        try renderPNG(SendConfirmationSheet(advisor: model, request: request), size: CGSize(width: 700, height: 560), to: output, as: "sheet")
        try renderPNG(SendConfirmationSheet(advisor: model, request: request, showsExactText: true), size: CGSize(width: 700, height: 760), to: output, as: "sheet-exact-text")

        let failing = AdvisorModel(engine: FakeAdviceEngine(sendFailure: .failed("Anthropic Claude did not accept the API key.")),
                                   keyStore: FakeKeyStore(saved: [.anthropic]), preferencesStore: InMemoryPreferences())
        failing.prepareRequest(for: [ItemRow.subject(for: items[0], categoryName: "Developer files")])
        failing.sendPending()
        try await waitUntil { failing.sendState != .sending }
        try renderPNG(SendConfirmationSheet(advisor: failing, request: try #require(failing.pendingRequest)), size: CGSize(width: 700, height: 460), to: output, as: "sheet-error")

        let sending = AdvisorModel(engine: FakeAdviceEngine(waitsForCancellation: true), keyStore: FakeKeyStore(saved: [.anthropic]),
                                   preferencesStore: InMemoryPreferences())
        sending.prepareRequest(for: [ItemRow.subject(for: items[0], categoryName: "Developer files")])
        sending.sendPending()
        try renderPNG(SendConfirmationSheet(advisor: sending, request: try #require(sending.pendingRequest)), size: CGSize(width: 700, height: 460), to: output, as: "sheet-sending")
        sending.cancelRequest()

        let onlyPrivate = await advisor()
        onlyPrivate.prepareRequest(for: [ItemRow.subject(for: items[1], categoryName: "Developer files")])
        try renderPNG(SendConfirmationSheet(advisor: onlyPrivate, request: try #require(onlyPrivate.pendingRequest)), size: CGSize(width: 700, height: 360), to: output, as: "sheet-nothing-to-send")
    }

    @Test func settings() async throws {
        try renderPNG(settings(await settingsAdvisor()), size: CGSize(width: 540, height: 540), to: output, as: "settings")
    }

    @Test func settingsWithChosenAndTypedModels() async throws {
        let model = await settingsAdvisor()
        model.preferences.models = [.anthropic: "claude-fable-5-2", .openAI: "a-model-the-list-does-not-know"]
        try renderPNG(settings(model), size: CGSize(width: 540, height: 540), to: output, as: "settings-models")
    }

    /// The tallest the pane gets without an error: no key yet and a typed model.
    @Test func settingsWithKeyBoxAndTypedModel() async throws {
        let model = await settingsAdvisor()
        model.preferences.provider = .openAI
        model.preferences.models = [.openAI: "a-model-the-list-does-not-know"]
        try renderPNG(settings(model), size: CGSize(width: 540, height: 540), to: output, as: "settings-tallest")
    }

    private func settings(_ advisor: AdvisorModel) -> some View {
        let presenter = SettingsPresenter()
        presenter.show(.advisor)
        return SettingsView(model: ScanModel(advisor: advisor), alerts: nil, loginItem: nil, settings: presenter)
    }

    /// With the app's real default models, so the menus show their names and prices.
    private func settingsAdvisor() async -> AdvisorModel {
        let engine = FakeAdviceEngine(providers: [
            AdviceProvider(id: .anthropic, name: "Anthropic Claude", defaultModel: "claude-haiku-5-5"),
            AdviceProvider(id: .openAI, name: "OpenAI", defaultModel: "gpt-6-luna"),
        ])
        let model = AdvisorModel(engine: engine, keyStore: FakeKeyStore(saved: [.anthropic]), preferencesStore: InMemoryPreferences())
        await model.refreshKeyStatus()
        return model
    }

    private static func item(_ path: String, gigabytes: Int64, folder: Bool = false) -> CategoryItem {
        var size = SizeTotal()
        size.add(logical: gigabytes * 1_000_000_000, allocated: gigabytes * 1_000_000_000)
        return CategoryItem(url: URL(fileURLWithPath: path), kind: folder ? .folder : .file, size: size)
    }
}
