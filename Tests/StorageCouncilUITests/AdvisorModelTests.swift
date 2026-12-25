import Foundation
import Testing
@testable import StorageCouncilUI

@Suite struct ItemAdviceTests {
    private let rule = BuiltInAdvice(
        verdict: AdviceVerdict(risk: .low, reason: "Rule.", source: .builtInRule(id: "r", title: "R")), recovery: .recreatedAutomatically)

    private func answer(_ risk: AdviceRisk) -> AdviceVerdict {
        AdviceVerdict(risk: risk, reason: "Answer.", source: .provider(name: "P", model: "m", date: Date(timeIntervalSince1970: 0)), confidence: .high)
    }

    @Test func showsTheHigherRiskWhenTheSourcesDisagree() {
        let higherAnswer = ItemAdvice(builtIn: rule, answer: answer(.high))
        #expect(higherAnswer.shown == answer(.high))
        #expect(higherAnswer.sourcesDisagree)

        var higherRule = rule
        higherRule.verdict.risk = .high
        let lowerAnswer = ItemAdvice(builtIn: higherRule, answer: answer(.medium))
        #expect(lowerAnswer.shown == higherRule.verdict)
        #expect(lowerAnswer.sourcesDisagree)
    }

    @Test func showsTheRuleWhenBothAgree() {
        let advice = ItemAdvice(builtIn: rule, answer: answer(.low))

        #expect(advice.shown == rule.verdict)
        #expect(!advice.sourcesDisagree)
    }

    @Test func anOutdatedAnswerCanRaiseTheRiskButNeverLowerIt() {
        var higher = ItemAdvice(builtIn: rule, answer: answer(.high))
        higher.answerOutdated = true
        #expect(higher.shown == answer(.high))
        #expect(higher.showsOutdatedAnswer)
        #expect(!higher.sourcesDisagree)

        var mediumRule = rule
        mediumRule.verdict.risk = .medium
        var lower = ItemAdvice(builtIn: mediumRule, answer: answer(.low))
        lower.answerOutdated = true
        #expect(lower.shown == mediumRule.verdict)
        #expect(!lower.showsOutdatedAnswer)

        var noRuleLow = ItemAdvice(answer: answer(.low))
        noRuleLow.answerOutdated = true
        #expect(noRuleLow.shown == nil)

        var noRuleMedium = ItemAdvice(answer: answer(.medium))
        noRuleMedium.answerOutdated = true
        #expect(noRuleMedium.shown == answer(.medium))
    }

    @Test func showsWhicheverSourceExists() {
        #expect(ItemAdvice(builtIn: rule).shown == rule.verdict)
        #expect(ItemAdvice(answer: answer(.medium)).shown == answer(.medium))
        #expect(ItemAdvice().shown == nil)
        #expect(!ItemAdvice(answer: answer(.high)).sourcesDisagree)
    }
}

@MainActor
@Suite struct AdvisorModelTests {
    private let cache = URL(fileURLWithPath: "/Users/example/Library/Caches/cache.db")
    private let notes = URL(fileURLWithPath: "/Users/example/Documents/notes.txt")
    private let mail = URL(fileURLWithPath: "/Users/example/Library/Mail/mail.db")

    private func subject(_ url: URL) -> AdviceSubject {
        AdviceSubject(url: url, isFolder: false, sizeBytes: 1_000, categoryName: "Documents")
    }

    private func advisor(_ engine: FakeAdviceEngine, keys: FakeKeyStore = FakeKeyStore(saved: [.anthropic]),
                         preferences: InMemoryPreferences = InMemoryPreferences()) -> AdvisorModel {
        AdvisorModel(engine: engine, keyStore: keys, preferencesStore: preferences, highlightDuration: .milliseconds(50))
    }

    @Test func preparingShowsTheRequestAndSendsNothing() {
        let engine = FakeAdviceEngine()
        let model = advisor(engine)

        model.prepareRequest(for: [subject(notes)])

        let request = model.pendingRequest
        #expect(request?.provider.id == .anthropic)
        #expect(request?.model == "claude-test-default")
        #expect(request?.sentItems == [notes])
        #expect(engine.recorded.sent.isEmpty)
        #expect(model.sendState == .idle)
    }

    @Test func usesTheChosenProviderAndTypedModel() {
        var preferences = AdvicePreferences()
        preferences.provider = .openAI
        preferences.models[.openAI] = "  typed-model \n"
        let model = advisor(FakeAdviceEngine(), preferences: InMemoryPreferences(preferences))

        model.prepareRequest(for: [subject(notes)])

        #expect(model.pendingRequest?.provider.id == .openAI)
        #expect(model.pendingRequest?.model == "typed-model")
    }

    @Test func anEmptyModelMeansTheDefault() {
        var preferences = AdvicePreferences()
        preferences.models[.anthropic] = "   "
        let model = advisor(FakeAdviceEngine(), preferences: InMemoryPreferences(preferences))

        #expect(model.model(for: model.providers[0]) == "claude-test-default")
    }

    @Test func aRequestThatCannotBePreparedIsReportedAndNotShown() {
        let model = advisor(FakeAdviceEngine(prepareFailure: .tooManyItems(limit: 50)))

        model.prepareRequest(for: [subject(notes)])

        #expect(model.pendingRequest == nil)
        #expect(model.prepareFailure == AdviceFailure.tooManyItems(limit: 50).message)
    }

    @Test func sendsExactlyTheShownRequestAndKeepsTheAnswers() async throws {
        let engine = FakeAdviceEngine(answers: ["notes.txt": .high])
        let model = advisor(engine)
        var changes = 0
        model.onAdviceChange = { changes += 1 }
        model.prepareRequest(for: [subject(notes)])
        let shown = try #require(model.pendingRequest)

        model.sendPending()
        #expect(model.sendState == .sending)
        #expect(model.asking == [notes])
        try await waitUntil { model.pendingRequest == nil }

        #expect(engine.recorded.sent == [shown.id])
        #expect(model.advice[notes]?.answer?.risk == .high)
        #expect(model.advice[notes]?.answer?.confidence == .medium)
        #expect(model.asking.isEmpty)
        #expect(changes == 1)
        #expect(model.justAnswered == [notes])
        try await waitUntil { model.justAnswered.isEmpty }
    }

    @Test func aFailedSendKeepsTheSheetOpenWithTheError() async throws {
        let model = advisor(FakeAdviceEngine(sendFailure: .failed("The Mac is offline.")))
        model.prepareRequest(for: [subject(notes)])

        model.sendPending()
        try await waitUntil { model.sendState != .sending }

        #expect(model.sendState == .failed("The Mac is offline."))
        #expect(model.pendingRequest != nil)
        #expect(model.failures[notes] == "The Mac is offline.")
        #expect(model.advice[notes]?.answer == nil)
    }

    @Test func aMissingKeyMarksTheProviderAsNeedingOne() async throws {
        let model = advisor(FakeAdviceEngine(sendFailure: .missingKey(.anthropic)))
        model.prepareRequest(for: [subject(notes)])

        model.sendPending()
        try await waitUntil { model.sendState != .sending }

        #expect(model.keyStatus[.anthropic] == .missing)
    }

    @Test func aRequestWithOnlyPrivateItemsCannotBeSent() {
        let engine = FakeAdviceEngine(privateNames: ["mail.db"])
        let model = advisor(engine)
        model.prepareRequest(for: [subject(mail)])

        model.sendPending()

        #expect(model.pendingRequest?.isEmpty == true)
        #expect(model.pendingRequest?.excluded.map(\.url) == [mail])
        #expect(model.sendState == .idle)
        #expect(engine.recorded.sent.isEmpty)
    }

    @Test func privateItemsAreNotMarkedAsAsked() async throws {
        let engine = FakeAdviceEngine(answers: ["notes.txt": .low], privateNames: ["mail.db"])
        let model = advisor(engine)
        model.prepareRequest(for: [subject(notes), subject(mail)])

        model.sendPending()

        #expect(model.asking == [notes])
        try await waitUntil { model.pendingRequest == nil }
        #expect(model.advice[mail] == nil)
    }

    @Test func cancellingWhileSendingStopsTheRequest() async throws {
        let engine = FakeAdviceEngine(waitsForCancellation: true)
        let model = advisor(engine)
        model.prepareRequest(for: [subject(notes)])
        model.sendPending()
        try await waitUntil { !engine.recorded.sent.isEmpty }

        model.cancelRequest()

        #expect(model.pendingRequest == nil)
        try await waitUntil { engine.recorded.sawCancellation && model.asking.isEmpty }
        #expect(model.advice[notes]?.answer == nil)
    }

    @Test func aStoppedRequestThatFinishesLateLeavesTheNextOneStoppable() async throws {
        let engine = FakeAdviceEngine(answers: ["notes.txt": .high], waitsForCancellation: true, holdsFirstSend: true)
        let model = advisor(engine)
        model.prepareRequest(for: [subject(notes)])
        model.sendPending()
        try await waitUntil { engine.recorded.sent.count == 1 }
        model.cancelRequest()

        // Stop ends the wait at once, even though the engine has not returned.
        #expect(model.asking.isEmpty)

        model.prepareRequest(for: [subject(notes), subject(cache)])
        model.sendPending()
        try await waitUntil { engine.recorded.sent.count == 2 }
        engine.releaseFirstSend()
        try await waitUntil { engine.recorded.returned == 1 }
        // Lets the main actor run the first request's finish.
        try await Task.sleep(for: .milliseconds(50))

        // The first request's answer arrived after Stop and is dropped, and
        // its late finish leaves the second request's items waiting.
        #expect(model.advice[notes]?.answer == nil)
        #expect(model.failures[notes] == nil)
        #expect(model.asking == [notes, cache])
        // Stop still reaches the second request.
        model.cancelRequest()
        try await waitUntil { engine.recorded.sawCancellation && model.asking.isEmpty }
        #expect(model.failures[cache] == nil)
    }

    @Test func sendsOnlyTheRequestTheSheetShows() {
        let engine = FakeAdviceEngine()
        let model = advisor(engine)
        model.prepareRequest(for: [subject(notes)])

        model.confirmSend(UUID())

        #expect(engine.recorded.sent.isEmpty)
        #expect(model.sendState == .idle)
    }

    @Test func usesOnlyAnswersForSentItemsAndReportsMissingOnes() async throws {
        let engine = FakeAdviceEngine(answers: ["notes.txt": .medium], privateNames: ["mail.db"], unsentAnswers: [mail])
        let model = advisor(engine)
        model.prepareRequest(for: [subject(notes), subject(cache), subject(mail)])

        model.sendPending()
        try await waitUntil { model.pendingRequest == nil }

        #expect(model.advice[notes]?.answer?.risk == .medium)
        #expect(model.advice[mail]?.answer == nil)
        #expect(model.advice[cache]?.answer == nil)
        #expect(model.failures[cache] != nil)
        #expect(model.justAnswered == [notes])
    }

    @Test func anAnswerIsOutdatedWhenTheItemChanges() async throws {
        let engine = FakeAdviceEngine(rules: ["notes.txt": .medium], answers: ["notes.txt": .low])
        let model = advisor(engine)
        model.checkBuiltIn([subject(notes)])
        model.prepareRequest(for: [subject(notes)])
        model.sendPending()
        try await waitUntil { model.pendingRequest == nil }
        #expect(model.advice[notes]?.sourcesDisagree == true)

        model.resultReplaced()
        model.checkBuiltIn([subject(notes)])
        #expect(model.advice[notes]?.answerOutdated == false)

        var grown = subject(notes)
        grown.sizeBytes += 1
        model.resultReplaced()
        model.checkBuiltIn([grown])
        let advice = try #require(model.advice[notes])
        #expect(advice.answerOutdated)
        #expect(advice.answer != nil)
        #expect(advice.shown?.risk == .medium)
        #expect(!advice.sourcesDisagree)
    }

    @Test func aFolderListedInAnotherCategoryKeepsItsAnswer() async throws {
        let folder = URL(fileURLWithPath: "/Users/example/Library/Caches/app", isDirectory: true)
        let inCaches = AdviceSubject(url: folder, isFolder: true, sizeBytes: 10_000, categoryName: "Caches")
        let inImages = AdviceSubject(url: folder, isFolder: true, sizeBytes: 1_000, categoryName: "Images")
        let model = advisor(FakeAdviceEngine(answers: ["app": .high]))
        model.checkBuiltIn([inCaches])
        model.prepareRequest(for: [inCaches])
        model.sendPending()
        try await waitUntil { model.pendingRequest == nil }

        model.resultReplaced()
        model.checkBuiltIn([inImages])
        #expect(model.advice[folder]?.shown?.risk == .high)

        var grown = inCaches
        grown.sizeBytes = 20_000
        model.checkBuiltIn([grown])
        #expect(model.advice[folder]?.answerOutdated == true)
    }

    @Test func checksEachItemOnceUntilANewResult() {
        let engine = FakeAdviceEngine(rules: ["cache.db": .low])
        let model = advisor(engine)

        #expect(model.checkBuiltIn([subject(cache), subject(notes)]))
        #expect(!model.checkBuiltIn([subject(cache), subject(notes)]))
        #expect(engine.recorded.builtIn == [cache, notes])
        #expect(model.advice[cache]?.builtIn?.verdict.risk == .low)
        #expect(model.advice[notes] == nil)

        model.resultReplaced()
        model.checkBuiltIn([subject(cache)])
        #expect(engine.recorded.builtIn == [cache, notes, cache])
    }

    @Test func savesPreferencesWhenTheyChange() {
        let store = InMemoryPreferences()
        let model = advisor(FakeAdviceEngine(), preferences: store)

        model.preferences.provider = .openAI
        model.preferences.models[.openAI] = "other-model"

        #expect(store.current.provider == .openAI)
        #expect(store.current.models[.openAI] == "other-model")
    }

    @Test func savingAKeyUpdatesTheStatusAndKeepsNoCopy() async {
        let keys = FakeKeyStore()
        let model = advisor(FakeAdviceEngine(), keys: keys)
        await model.refreshKeyStatus()
        #expect(model.keyStatus[.anthropic] == .missing)
        let sentinel = "sk-SENTINEL-0123456789abcdef"

        #expect(await model.saveKey(sentinel, for: .anthropic) == nil)

        #expect(keys.storedKey(for: .anthropic) == sentinel)
        #expect(model.keyStatus[.anthropic] == .saved)
        var dumped = ""
        dump(model, to: &dumped)
        #expect(!dumped.contains("SENTINEL"))
    }

    @Test func anInvalidKeyIsRefusedAndTheSavedOneStays() async {
        let keys = FakeKeyStore(saved: [.anthropic])
        let model = advisor(FakeAdviceEngine(), keys: keys)
        await model.refreshKeyStatus()

        let failure = await model.saveKey("not a key SENTINEL", for: .anthropic)

        #expect(failure == AdviceFailure.invalidKey.message)
        #expect(failure?.contains("SENTINEL") == false)
        #expect(model.keyStatus[.anthropic] == .saved)
        #expect(keys.storedKey(for: .anthropic) == "saved-before-the-test")
    }

    /// The Keychain can hold a check while it asks the user. The window must
    /// stay usable, and the late answer must not undo what happened since.
    @Test func aSlowKeyCheckNeitherBlocksNorReplacesANewerStatus() async throws {
        let keys = SlowKeyStore()
        let model = AdvisorModel(engine: FakeAdviceEngine(), keyStore: keys, preferencesStore: InMemoryPreferences())
        let check = Task { await model.refreshKeyStatus() }
        try await waitUntil { keys.isChecking }
        // Had the check held the main actor, it would have ended by now.
        #expect(model.keyStatus[.anthropic] == nil)

        #expect(await model.saveKey("sk-new", for: .anthropic) == nil)
        #expect(model.keyStatus[.anthropic] == .saved)
        keys.release()
        await check.value

        #expect(model.keyStatus[.anthropic] == .saved)
    }

    @Test func onlyOneKeyChangeRunsAtATime() async throws {
        let keys = SlowKeyStore()
        let model = AdvisorModel(engine: FakeAdviceEngine(), keyStore: keys, preferencesStore: InMemoryPreferences())
        let first = Task { await model.saveKey(SlowKeyStore.heldKey, for: .anthropic) }
        try await waitUntil { keys.recordedChanges.count == 1 }
        #expect(model.changingKey == [.anthropic])

        #expect(await model.saveKey("sk-second", for: .anthropic) == "Another change to this key is still in progress.")
        await model.deleteKey(for: .anthropic)
        #expect(await model.saveKey("sk-other", for: .openAI) == nil)
        keys.release()
        #expect(await first.value == nil)

        #expect(keys.recordedChanges == [SlowKeyStore.heldKey, "sk-other"])
        #expect(model.keyStatus[.anthropic] == .saved)
        #expect(model.changingKey.isEmpty)
        await model.deleteKey(for: .anthropic)
        #expect(model.keyStatus[.anthropic] == .missing)
    }

    @Test func removingAKey() async {
        let keys = FakeKeyStore(saved: [.openAI])
        let model = advisor(FakeAdviceEngine(), keys: keys)

        await model.deleteKey(for: .openAI)

        #expect(keys.storedKey(for: .openAI) == nil)
        #expect(model.keyStatus[.openAI] == .missing)
    }

    @Test func aKeyStoreFailureIsShownAsTheStatus() async {
        let keys = FakeKeyStore()
        keys.failure = .failed("The keychain returned status -25308.")
        let model = advisor(FakeAdviceEngine(), keys: keys)

        await model.refreshKeyStatus()

        #expect(model.keyStatus[.anthropic] == .failed("The keychain returned status -25308."))
    }
}

/// Polls the main actor until the condition holds, failing after two seconds.
@MainActor
func waitUntil(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
    let deadline = ContinuousClock.now + .seconds(2)
    while !condition() {
        guard ContinuousClock.now < deadline else {
            Issue.record("Timed out waiting", sourceLocation: sourceLocation)
            return
        }
        try await Task.sleep(for: .milliseconds(5))
    }
}
