import SwiftUI
import Testing
@testable import StorageCouncilUI

/// Draws the API key rows in every state, in light and dark appearance, for a
/// person to look at. It checks nothing on its own. Run with
/// `STORAGE_COUNCIL_RENDER_DIR=/some/folder swift test --filter ProviderKeyRowsRendering`.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["STORAGE_COUNCIL_RENDER_DIR"] != nil))
struct ProviderKeyRowsRenderingTests {
    private let output = URL(fileURLWithPath: ProcessInfo.processInfo.environment["STORAGE_COUNCIL_RENDER_DIR"] ?? "/dev/null")
    private let claude = AdviceProvider(id: .anthropic, name: "Anthropic Claude", defaultModel: "claude-haiku-5-5")

    private func advisor(saved: Bool = true, _ check: Result<AdviceKeyCheck, AdviceFailure>? = nil) async -> AdvisorModel {
        let model = AdvisorModel(engine: FakeAdviceEngine(providers: [claude], keyChecks: [check ?? .success(.works)]),
                                 keyStore: FakeKeyStore(saved: saved ? [.anthropic] : []), preferencesStore: InMemoryPreferences())
        await model.refreshKeyStatus()
        if check != nil { await model.checkKey(for: claude) }
        return model
    }

    private func failedSave() async -> AdvisorModel {
        let model = await advisor()
        _ = await model.saveKey("not a key", for: .anthropic)
        return model
    }

    @Test func everyState() async throws {
        let states: [(String, ProviderKeyRows)] = [
            ("Missing", ProviderKeyRows(advisor: await advisor(saved: false), provider: claude)),
            ("Replacing", ProviderKeyRows(advisor: await advisor(), provider: claude, isReplacing: true)),
            ("Not saved", ProviderKeyRows(advisor: await failedSave(), provider: claude)),
            ("Saved", ProviderKeyRows(advisor: await advisor(), provider: claude)),
            ("Works", ProviderKeyRows(advisor: await advisor(.success(.works)), provider: claude)),
            ("Not accepted", ProviderKeyRows(advisor: await advisor(.success(.notAccepted)), provider: claude)),
            ("Other model", ProviderKeyRows(advisor: await advisor(.success(.modelUnavailable)), provider: claude)),
            ("Forbidden", ProviderKeyRows(advisor: await advisor(.success(.forbidden)), provider: claude)),
            ("Offline", ProviderKeyRows(advisor: await advisor(.failure(.failed("The connection failed. Check that the Mac is online."))), provider: claude)),
        ]
        let form = Form {
            ForEach(states, id: \.0) { state in Section(state.0) { state.1 } }
        }.formStyle(.grouped)
        try renderPNG(form, size: CGSize(width: 540, height: 1320), to: output, as: "key-rows")
    }
}
