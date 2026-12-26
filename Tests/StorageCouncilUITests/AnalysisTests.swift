import Foundation
import Testing
@testable import StorageCouncilUI

private func url(_ name: String) -> URL { URL(filePath: "/Users/example/" + name) }

private func subjects(_ names: [String]) -> [AdviceSubject] {
    names.map { AdviceSubject(url: url($0), isFolder: false, sizeBytes: 1_000, categoryName: "Documents") }
}

@MainActor
private func advisor(_ engine: FakeAdviceEngine, preferences: InMemoryPreferences = InMemoryPreferences()) -> AdvisorModel {
    AdvisorModel(engine: engine, keyStore: FakeKeyStore(saved: [.anthropic]), preferencesStore: preferences,
                 highlightDuration: .milliseconds(20), rateLimitDelays: [.milliseconds(1), .milliseconds(1)])
}

@MainActor
@Suite struct PromptTests {
    @Test func startsWithTheSuggestionAndSendsWhatTheUserWrites() async throws {
        let engine = FakeAdviceEngine(answers: ["a": .low])
        let preferences = InMemoryPreferences()
        let model = advisor(engine, preferences: preferences)
        model.prepareRequest(for: subjects(["a"]))
        let opened = try #require(model.pendingRequest)
        #expect(model.promptDraft == engine.suggestedPrompt && model.usesSuggestedPrompt)

        model.usePrompt("My own prompt.")

        let shown = try #require(model.pendingRequest)
        // The same identity keeps the sheet open while the user types.
        #expect(shown.id == opened.id)
        #expect(shown.instruction == "My own prompt. Fixed part.")
        #expect(shown.serializedRows == opened.serializedRows)
        #expect(engine.recorded.sent.isEmpty)
        // The text the sheet opened with is no longer the one shown.
        model.confirmSend(opened.id, instruction: opened.instruction)
        #expect(model.sendState == .idle)
        model.sendPending()
        try await waitUntil { model.pendingRequest == nil }
        #expect(engine.recorded.instructions == ["My own prompt. Fixed part."])
        #expect(preferences.current.prompt == "My own prompt.")

        model.prepareRequest(for: subjects(["a"]))
        #expect(model.promptDraft == "My own prompt." && !model.usesSuggestedPrompt)
        #expect(model.pendingRequest?.instruction == "My own prompt. Fixed part.")
        model.useSuggestedPrompt()
        #expect(model.pendingRequest?.instruction == "Suggested prompt. Fixed part.")
        #expect(preferences.current.prompt == nil)
    }

    @Test func aPromptThatCannotBeUsedTurnsSendOffAndIsNotKept() {
        let engine = FakeAdviceEngine()
        let preferences = InMemoryPreferences()
        let model = advisor(engine, preferences: preferences)
        model.prepareRequest(for: subjects(["a"]))
        let long = String(repeating: "x", count: FakeAdviceEngine.promptLimit + 1)

        model.usePrompt(long)

        #expect(model.promptDraft == long && model.promptProblem != nil)
        #expect(preferences.current.prompt == nil)
        model.sendPending()
        #expect(model.sendState == .idle && model.asking.isEmpty)
        model.usePrompt("Short.")
        #expect(model.promptProblem == nil)
    }

    @Test func anEmptyPromptIsSentAsShownAndTheSuggestionReturnsNextTime() {
        let model = advisor(FakeAdviceEngine())
        model.prepareRequest(for: subjects(["a"]))
        model.usePrompt("")
        #expect(model.pendingRequest?.instruction == " Fixed part.")
        model.cancelRequest()
        model.prepareRequest(for: subjects(["a"]))
        #expect(model.usesSuggestedPrompt)
    }

    @Test func thePromptIsFixedWhileSending() async throws {
        let model = advisor(FakeAdviceEngine(waitsForCancellation: true))
        model.prepareRequest(for: subjects(["a"]))
        model.sendPending()
        model.usePrompt("Too late.")
        #expect(model.usesSuggestedPrompt)
        #expect(model.pendingRequest?.instruction == "Suggested prompt. Fixed part.")
        model.cancelRequest()
    }
}

@MainActor
@Suite struct AnalysisTests {
    private let names = ["a", "b", "c", "d", "e"]
    private let answers: [String: AdviceRisk] = ["a": .low, "b": .medium, "c": .high, "d": .low, "e": .low]

    @Test func sendsEveryPartOnceAfterOneConfirmation() async throws {
        let engine = FakeAdviceEngine(answers: answers, privateNames: ["secret"])
        let model = advisor(engine)

        await model.prepareAnalysis(for: subjects(names + ["secret"]))
        let request = try #require(model.pendingRequest)
        #expect(request.isAnalysis && request.parts.count == 3 && request.rows.count == 5)
        #expect(request.excluded.map(\.url) == [url("secret")])
        #expect(engine.recorded.sent.isEmpty && model.analysis == nil)

        model.sendPending()
        #expect(model.pendingRequest == nil)
        #expect(model.analysis?.isRunning == true && model.analysis?.total == 5)
        #expect(model.asking == Set(names.map(url)))
        try await waitUntil { model.analysis?.phase == .finished }

        #expect(engine.recorded.parts.sorted() == [0, 1, 2])
        #expect(Set(engine.recorded.sent) == [request.id])
        #expect(Set(engine.recorded.instructions) == [request.instruction])
        #expect(model.analysis?.answered == 5 && model.analysis?.failure == nil)
        #expect(model.advice[url("c")]?.answer?.risk == .high)
        #expect(model.advice[url("secret")]?.answer == nil)
        #expect(model.asking.isEmpty)
        model.dismissAnalysis()
        #expect(model.analysis == nil)
    }

    @Test func aFailedPartIsReportedAndCanBeAskedAgain() async throws {
        let engine = FakeAdviceEngine(answers: answers, partFailures: [1: [.failed("The answer could not be read.")]])
        let model = advisor(engine)
        await model.prepareAnalysis(for: subjects(names))
        model.sendPending()
        try await waitUntil { model.analysis?.phase == .finished }

        #expect(model.analysis?.answered == 3 && model.analysis?.failed == 2 && model.hasUnanswered)
        #expect(model.analysis?.failure == "The answer could not be read.")
        #expect(Set(model.failures.keys) == [url("c"), url("d")])
        let sent = engine.recorded.sent.count

        await model.prepareAnalysisOfTheRest(of: subjects(names))
        // Asked for again, and still only sent after a new confirmation.
        #expect(Set(model.pendingRequest?.sentItems ?? []) == [url("c"), url("d")])
        #expect(engine.recorded.sent.count == sent)
        model.sendPending()
        try await waitUntil { model.analysis?.phase == .finished }
        #expect(model.analysis?.answered == 2 && model.failures.isEmpty)
    }

    @Test func aRefusedKeyEndsTheAnalysis() async throws {
        let many = (0..<20).map { "f\($0)" }
        let engine = FakeAdviceEngine(sendFailure: .refusedKey("The key was refused."))
        let model = advisor(engine)
        await model.prepareAnalysis(for: subjects(many))
        model.sendPending()
        try await waitUntil { model.analysis?.phase == .finished }

        #expect(engine.recorded.sent.count <= 2)
        #expect(model.analysis?.failed == 20 && model.analysis?.failure == "The key was refused.")
        #expect(model.asking.isEmpty && model.failures.count == 20)
    }

    @Test func repeatedFailuresWithoutAnyAnswerEndTheAnalysis() async throws {
        let engine = FakeAdviceEngine(sendFailure: .failed("The connection failed."))
        let model = advisor(engine)
        await model.prepareAnalysis(for: subjects((0..<20).map { "f\($0)" }))
        model.sendPending()
        try await waitUntil { model.analysis?.phase == .finished }
        #expect(engine.recorded.sent.count <= 3)
        #expect(model.analysis?.failed == 20 && model.asking.isEmpty)
    }

    @Test func waitsAndSendsTheSamePartAgainWhenThereAreTooManyRequests() async throws {
        let engine = FakeAdviceEngine(answers: answers, partFailures: [0: [.rateLimited("Slow down."), .rateLimited("Slow down.")]])
        let model = advisor(engine)
        await model.prepareAnalysis(for: subjects(names))
        model.sendPending()
        try await waitUntil { model.analysis?.phase == .finished }
        #expect(engine.recorded.parts.count { $0 == 0 } == 3)
        #expect(model.analysis?.answered == 5 && model.analysis?.failure == nil)
    }

    @Test func givesUpAfterTheLastWait() async throws {
        let engine = FakeAdviceEngine(answers: answers, partFailures: [0: Array(repeating: .rateLimited("Slow down."), count: 9)])
        let model = advisor(engine)
        await model.prepareAnalysis(for: subjects(names))
        model.sendPending()
        try await waitUntil { model.analysis?.phase == .finished }
        #expect(engine.recorded.parts.count { $0 == 0 } == 3)
        #expect(model.analysis?.answered == 3 && model.analysis?.failure == "Slow down.")
    }

    @Test func stopKeepsWhatArrivedAndSendsNothingMore() async throws {
        // Ten parts, two at a time. The first is held, so the others go one by one.
        let many = (0..<20).map { "f\($0)" }
        let engine = FakeAdviceEngine(answers: Dictionary(uniqueKeysWithValues: many.map { ($0, .low) }), holdsFirstSend: true,
                                      partFailures: [4: Array(repeating: .rateLimited("Slow down."), count: 99)])
        let model = AdvisorModel(engine: engine, keyStore: FakeKeyStore(saved: [.anthropic]), preferencesStore: InMemoryPreferences(),
                                 rateLimitDelays: [.seconds(60)])
        await model.prepareAnalysis(for: subjects(many))
        model.sendPending()
        // One part is held and another waits out a limit, so nothing else can start.
        try await waitUntil { model.analysis?.waiting == 1 }
        let answered = try #require(model.analysis?.answered)
        let sent = engine.recorded.sent.count
        #expect(sent < 10 && answered > 0)

        model.stopAnalysis()
        #expect(model.analysis?.phase == .stopped && model.asking.isEmpty)
        engine.releaseFirstSend()
        try await Task.sleep(for: .milliseconds(100))

        #expect(engine.recorded.sent.count == sent)
        #expect(model.analysis?.answered == answered)
        #expect(model.advice.values.count { $0.answer != nil } == answered)
    }

    @Test func aRefusedKeyStopsThePartThatIsStillWaiting() async throws {
        let engine = FakeAdviceEngine(answers: answers, partFailures: [0: [.rateLimited("Slow down.")], 1: [.refusedKey("The key was refused.")]])
        let model = AdvisorModel(engine: engine, keyStore: FakeKeyStore(saved: [.anthropic]), preferencesStore: InMemoryPreferences(),
                                 rateLimitDelays: [.seconds(60)])
        await model.prepareAnalysis(for: subjects(names))
        model.sendPending()
        // Without cancelling the waiting part this would take a minute.
        try await waitUntil { model.analysis?.phase == .finished }
        #expect(model.analysis?.failure == "The key was refused." && model.analysis?.waiting == 0)
        #expect(engine.recorded.sent.count == 2)
    }

    @Test func aLimitThatOutlastsEveryWaitTwiceInARowEndsTheAnalysis() async throws {
        let many = (0..<20).map { "f\($0)" }
        let limited = Array(repeating: AdviceFailure.rateLimited("Slow down."), count: 9)
        let engine = FakeAdviceEngine(answers: Dictionary(uniqueKeysWithValues: many.map { ($0, .low) }),
                                      partFailures: Dictionary(uniqueKeysWithValues: (2..<10).map { ($0, limited) }))
        let model = advisor(engine)
        await model.prepareAnalysis(for: subjects(many))
        model.sendPending()
        try await waitUntil { model.analysis?.phase == .finished }
        #expect(model.analysis?.answered == 4 && model.analysis?.failed == 16)
        #expect(Set(engine.recorded.parts).count <= 5)
        #expect(model.asking.isEmpty)
    }

    @Test func aPromptChangedWhileTheAnalysisIsPreparedIsTheOneShownAndSent() async throws {
        let engine = FakeAdviceEngine(answers: answers, holdsPreparation: true)
        let model = advisor(engine)
        let preparing = Task { await model.prepareAnalysis(for: subjects(names)) }
        try await waitUntil { engine.recorded.prepared.count == 1 }
        model.prepareRequest(for: subjects(["a"]))
        model.usePrompt("My new prompt.")
        model.cancelRequest()
        engine.releasePreparation()
        await preparing.value

        #expect(model.promptDraft == "My new prompt.")
        #expect(model.pendingRequest?.instruction == "My new prompt. Fixed part.")
        #expect(model.pendingRequest?.isAnalysis == true)
    }

    @Test func theRestLeavesOutItemsAnsweredOrGoneSince() async throws {
        let engine = FakeAdviceEngine(answers: answers, partFailures: [1: [.failed("Unreadable.")]])
        let model = advisor(engine)
        await model.prepareAnalysis(for: subjects(names))
        model.sendPending()
        try await waitUntil { model.analysis?.phase == .finished }
        #expect(model.hasUnanswered)

        // "d" is no longer listed.
        await model.prepareAnalysisOfTheRest(of: subjects(["a", "b", "c", "e"]))
        #expect(model.pendingRequest?.sentItems == [url("c")])
        model.cancelRequest()
        for name in ["c", "d"] {
            model.prepareRequest(for: subjects([name]))
            model.sendPending()
            try await waitUntil { model.pendingRequest == nil }
        }
        #expect(!model.hasUnanswered)
    }

    @Test func nothingToAnalyzeSaysSo() async {
        let model = advisor(FakeAdviceEngine())
        await model.prepareAnalysis(for: [])
        #expect(model.pendingRequest == nil && model.prepareFailure != nil)
    }

    @Test func onlyOneAnalysisRunsAtATime() async throws {
        let model = advisor(FakeAdviceEngine(waitsForCancellation: true))
        await model.prepareAnalysis(for: subjects(names))
        model.sendPending()
        await model.prepareAnalysis(for: subjects(names))
        #expect(model.pendingRequest == nil)
        model.dismissAnalysis()
        #expect(model.analysis?.isRunning == true)
        model.stopAnalysis()
    }

    @Test func whatAnItemIsComesFromTheAnswerThenTheRule() {
        let rule = AdviceVerdict(risk: .high, reason: "r", source: .builtInRule(id: "x", title: "Project file"))
        var advice = ItemAdvice(builtIn: BuiltInAdvice(verdict: rule, recovery: .notRecoverable))
        #expect(advice.what == "Project file")
        advice.builtIn?.project = AdviceProject(name: "site", isOnGitHub: true)
        #expect(advice.what == "Project file, site")
        advice.answer = AdviceVerdict(risk: .high, reason: "r", source: .provider(name: "P", model: "m", date: .now), what: "The site's intro video")
        #expect(advice.what == "The site's intro video")
        // An answer about what was there before does not describe the item now.
        advice.answerOutdated = true
        #expect(advice.what == "Project file, site")
        #expect(ItemAdvice().what == nil)
    }
}
