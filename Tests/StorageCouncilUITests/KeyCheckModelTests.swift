import Foundation
import Testing
@testable import StorageCouncilUI

@MainActor
@Suite struct KeyCheckModelTests {
    private let claude = AdviceProvider(id: .anthropic, name: "Anthropic Claude", defaultModel: "claude-test-default")

    private func advisor(_ engine: FakeAdviceEngine, keys: any AdviceKeyStore = FakeKeyStore(saved: [.anthropic])) -> AdvisorModel {
        AdvisorModel(engine: engine, keyStore: keys, preferencesStore: InMemoryPreferences())
    }

    @Test func nothingIsCheckedUntilItIsAskedFor() async {
        let engine = FakeAdviceEngine()
        let model = advisor(engine)
        await model.refreshKeyStatus()
        #expect(await model.saveKey("sk-new", for: .anthropic) == nil)
        model.preferences.models[.anthropic] = "another"

        #expect(engine.recorded.keyChecks.isEmpty)
        #expect(model.keyCheck(for: claude) == nil)
    }

    @Test(arguments: [AdviceKeyCheck.works, .modelUnavailable, .notAccepted, .forbidden])
    func theAnswerIsKeptWithTheModelItIsAbout(_ answer: AdviceKeyCheck) async {
        let engine = FakeAdviceEngine(keyChecks: [.success(answer)])
        let model = advisor(engine)

        await model.checkKey(for: claude)

        #expect(engine.recorded.keyChecks == ["anthropic claude-test-default"])
        #expect(model.keyCheck(for: claude) == .checked(answer))
        #expect(!model.isCheckingKey(for: claude))
        model.preferences.models[.anthropic] = "another"
        #expect(model.keyCheck(for: claude) == nil)
        model.preferences.models[.anthropic] = nil
        #expect(model.keyCheck(for: claude) == .checked(answer))
    }

    @Test func aCheckThatFailsSaysSoAndCanBeRepeated() async {
        let engine = FakeAdviceEngine(keyChecks: [.failure(.failed("The Mac is offline.")), .success(.works)])
        let model = advisor(engine)

        await model.checkKey(for: claude)
        #expect(model.keyCheck(for: claude) == .failed("The Mac is offline."))
        await model.checkKey(for: claude)
        #expect(model.keyCheck(for: claude) == .checked(.works))
    }

    @Test func aKeyThatIsGoneIsShownAsMissing() async {
        let model = advisor(FakeAdviceEngine(keyChecks: [.failure(.missingKey(.anthropic))]))
        await model.refreshKeyStatus()
        #expect(model.keyStatus[.anthropic] == .saved)

        await model.checkKey(for: claude)

        #expect(model.keyStatus[.anthropic] == .missing)
        #expect(model.keyCheck(for: claude) == nil)
        #expect(!model.isCheckingKey(for: claude))
    }

    @Test func saveAndCheckChecksOnlyAKeyThatWasSaved() async {
        let engine = FakeAdviceEngine()
        let keys = FakeKeyStore()
        let model = advisor(engine, keys: keys)
        var saved: [String?] = []

        await model.saveAndCheckKey("not a key", for: claude) { saved.append(keys.storedKey(for: .anthropic)) }
        #expect(saved.isEmpty && engine.recorded.keyChecks.isEmpty)
        #expect(model.saveFailures[.anthropic] != nil)

        await model.saveAndCheckKey("sk-new", for: claude) {
            saved.append(keys.storedKey(for: .anthropic))
            #expect(engine.recorded.keyChecks.isEmpty)
        }
        #expect(saved == ["sk-new"])
        #expect(engine.recorded.keyChecks == ["anthropic claude-test-default"])
        #expect(model.keyCheck(for: claude) == .checked(.works))
    }

    /// Whatever an old check says, it is not about the key that is there now.
    @Test(arguments: [Result<AdviceKeyCheck, AdviceFailure>.success(.works), .failure(.missingKey(.anthropic))], [true, false])
    func aLateAnswerChangesNothingAfterAKeyChange(_ late: Result<AdviceKeyCheck, AdviceFailure>, removes: Bool) async throws {
        let engine = FakeAdviceEngine(keyChecks: [late], holdsFirstKeyCheck: true)
        let model = advisor(engine)
        let old = Task { await model.checkKey(for: claude) }
        try await waitUntil { engine.recorded.keyChecks.count == 1 }

        if removes { await model.deleteKey(for: .anthropic) } else { _ = await model.saveKey("sk-new", for: .anthropic) }
        engine.releaseFirstKeyCheck()
        await old.value

        #expect(model.keyStatus[.anthropic] == (removes ? .missing : .saved))
        #expect(model.keyCheck(for: claude) == nil)
        #expect(!model.isCheckingKey(for: claude))
    }

    @Test func anotherModelCanBeCheckedWithoutWaitingForTheFirst() async throws {
        let engine = FakeAdviceEngine(keyChecks: [.success(.works), .success(.modelUnavailable)], holdsFirstKeyCheck: true)
        let model = advisor(engine)
        let first = Task { await model.checkKey(for: claude) }
        try await waitUntil { engine.recorded.keyChecks.count == 1 }
        #expect(model.isCheckingKey(for: claude))

        model.preferences.models[.anthropic] = "another"
        #expect(!model.isCheckingKey(for: claude))
        await model.checkKey(for: claude)
        #expect(model.keyCheck(for: claude) == .checked(.modelUnavailable))
        engine.releaseFirstKeyCheck()
        await first.value

        #expect(model.keyCheck(for: claude) == .checked(.modelUnavailable))
        #expect(engine.recorded.keyChecks == ["anthropic claude-test-default", "anthropic another"])
    }

    @Test(arguments: [(AdviceFailure.refusedKey("Refused."), true), (.failed("The Mac is offline."), false)])
    func aRefusedRequestEndsAnEarlierGoodCheck(_ failure: AdviceFailure, forgets: Bool) async throws {
        let model = advisor(FakeAdviceEngine(sendFailure: failure))
        await model.checkKey(for: claude)
        #expect(model.keyCheck(for: claude) == .checked(.works))

        model.prepareRequest(for: [AdviceSubject(url: URL(filePath: "/tmp/a"), isFolder: false, sizeBytes: 1, categoryName: "Other")])
        model.sendPending()
        try await waitUntil { model.sendState == .failed(failure.message) }

        #expect(model.keyCheck(for: claude) == (forgets ? nil : .checked(.works)))
    }

    @Test func savingOrRemovingAKeyForgetsWhatWasSaidAboutTheOldOne() async {
        let model = advisor(FakeAdviceEngine())
        await model.checkKey(for: claude)
        #expect(model.keyCheck(for: claude) == .checked(.works))
        #expect(await model.saveKey("not a key", for: .anthropic) != nil)
        #expect(model.keyCheck(for: claude) == .checked(.works))

        #expect(await model.saveKey("sk-new", for: .anthropic) == nil)
        #expect(model.keyCheck(for: claude) == nil)

        await model.checkKey(for: claude)
        await model.deleteKey(for: .anthropic)
        #expect(model.keyCheck(for: claude) == nil)
    }

    @Test func aFailedSaveStaysOnRecordUntilItIsDealtWith() async {
        let model = advisor(FakeAdviceEngine())
        func fail() async { _ = await model.saveKey("not a key SENTINEL", for: .anthropic) }

        await fail()
        #expect(model.saveFailures == [.anthropic: AdviceFailure.invalidKey.message])
        #expect(await model.saveKey("sk-other", for: .openAI) == nil)
        #expect(model.saveFailures[.anthropic] != nil, "another provider's save does not clear it")
        model.dismissSaveFailure(for: .anthropic)
        #expect(model.saveFailures.isEmpty)

        await fail()
        #expect(await model.saveKey("sk-new", for: .anthropic) == nil)
        #expect(model.saveFailures.isEmpty)

        await fail()
        await model.deleteKey(for: .anthropic)
        #expect(model.saveFailures.isEmpty)
    }

    /// The first check asks about the old key and answers after the new key
    /// was saved and checked.
    @Test func aLateAnswerAboutTheOldKeyIsDropped() async throws {
        let engine = FakeAdviceEngine(keyChecks: [.success(.works), .success(.notAccepted)], holdsFirstKeyCheck: true)
        let model = advisor(engine)
        let old = Task { await model.checkKey(for: claude) }
        try await waitUntil { engine.recorded.keyChecks.count == 1 }
        #expect(model.isCheckingKey(for: claude))
        await model.checkKey(for: claude)
        #expect(engine.recorded.keyChecks.count == 1, "only one check at a time")

        #expect(await model.saveKey("sk-new", for: .anthropic) == nil)
        #expect(!model.isCheckingKey(for: claude))
        await model.checkKey(for: claude)
        #expect(model.keyCheck(for: claude) == .checked(.notAccepted))
        engine.releaseFirstKeyCheck()
        await old.value

        #expect(model.keyCheck(for: claude) == .checked(.notAccepted))
    }

    @Test func noCheckStartsWhileTheKeyIsBeingChanged() async throws {
        let keys = SlowKeyStore()
        let engine = FakeAdviceEngine()
        let model = advisor(engine, keys: keys)
        let save = Task { await model.saveKey(SlowKeyStore.heldKey, for: .anthropic) }
        try await waitUntil { keys.recordedChanges.count == 1 }

        await model.checkKey(for: claude)
        #expect(engine.recorded.keyChecks.isEmpty)
        keys.release()
        #expect(await save.value == nil)
    }

    @Test func theStatusLineSaysWhatIsKnown() {
        func line(_ status: AdvisorModel.KeyStatus, _ check: AdvisorModel.KeyCheckResult? = nil, checking: Bool = false) -> KeyStatusMessage {
            KeyStatusMessage(status: status, check: check, isChecking: checking, provider: claude, modelName: "Claude Haiku 5.5")
        }
        #expect(line(.missing).text == "Not added")
        #expect(line(.saved).text == "Saved, not checked")
        #expect(line(.saved, checking: true).text == "Asking Anthropic…")
        #expect(line(.saved, .checked(.works)).text == "Key works with Claude Haiku 5.5")
        #expect(line(.saved, .checked(.notAccepted)).text == "Anthropic did not accept this key")
        #expect(line(.saved, .checked(.modelUnavailable)).text == "Key works, but not for this model")
        #expect(line(.saved, .failed("The Mac is offline.")).text == "Could not check the key. The Mac is offline.")
        // Only a refused key and a Keychain failure are problems with the key.
        #expect(line(.saved, .checked(.notAccepted)).tone == .problem)
        #expect(line(.failed("x")).tone == .problem)
        for check: AdvisorModel.KeyCheckResult in [.checked(.modelUnavailable), .checked(.forbidden), .failed("x")] {
            #expect(line(.saved, check).tone == .warning)
        }
        // A missing key is never shown as good, whatever an old check said.
        #expect(line(.missing, .checked(.works)).tone == .neutral)
    }
}
