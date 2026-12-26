import Foundation
import Observation

/// The advisor's state for the window: advice per item, the request waiting
/// for confirmation, and the provider settings.
///
/// Nothing about an item is sent except by `confirmSend(_:instruction:)`,
/// which the confirmation sheet's Send button calls with the request the sheet
/// shows. An analysis of the whole scan is confirmed the same way, once, and
/// then sends its parts one after another. The only other request is `checkKey(for:)`, which the key
/// buttons in Settings call; it sends the key and the model's ID.
@MainActor
@Observable
public final class AdvisorModel {
    public enum SendState: Equatable {
        case idle
        case sending
        case failed(String)
    }

    public enum KeyStatus: Equatable {
        case unknown
        case saved
        case missing
        case failed(String)
    }

    /// The outcome of the last check of a saved key.
    public enum KeyCheckResult: Equatable {
        case checked(AdviceKeyCheck)
        /// The check did not finish, so it says nothing about the key.
        case failed(String)
    }

    /// An analysis of the whole scan, from Send until the user closes its line.
    public struct Analysis: Equatable {
        public enum Phase: Equatable {
            case running
            case stopped
            case finished
        }

        public let providerName: String
        public let total: Int
        public internal(set) var answered = 0
        public internal(set) var failed = 0
        public internal(set) var phase = Phase.running
        /// Why items have no answer, if any failed.
        public internal(set) var failure: String?

        /// Parts waiting because the provider reported too many requests.
        public internal(set) var waiting = 0

        public var isRunning: Bool { phase == .running }
    }

    // Private so that items are sent only by `confirmSend`.
    private let engine: any AdviceEngine
    private let keyStore: any AdviceKeyStore
    private let preferencesStore: any AdvicePreferencesStore

    /// Advice by item URL. Built-in advice is worked out again for each
    /// result. A provider's answer is kept across rescans, but is marked
    /// outdated when the item no longer matches what was asked about.
    public private(set) var advice: [URL: ItemAdvice] = [:]
    /// Items in a request that is being sent.
    public private(set) var asking: Set<URL> = []
    /// The last failure for items whose request failed, until they are asked again.
    public private(set) var failures: [URL: String] = [:]
    /// Items whose answer just arrived, highlighted briefly.
    public private(set) var justAnswered: Set<URL> = []
    /// The request the confirmation sheet shows. Setting it to `nil`
    /// dismisses the sheet.
    public var pendingRequest: AdviceRequestPreview? {
        didSet { if pendingRequest?.id != oldValue?.id { sendState = .idle } }
    }
    public private(set) var sendState: SendState = .idle
    /// The text of the sheet's prompt field.
    public private(set) var promptDraft = ""
    /// Why the text in the prompt field cannot be used. Send is off until it can.
    public private(set) var promptProblem: String?
    public private(set) var analysis: Analysis?
    /// Whether the request for an analysis is being put together.
    public private(set) var isPreparingAnalysis = false
    /// Why a request could not be prepared, shown as an alert.
    public var prepareFailure: String?
    public private(set) var keyStatus: [AdviceProviderID: KeyStatus] = [:]
    /// Providers whose key is being saved or removed. One change at a time,
    /// so a change held by a Keychain prompt cannot overwrite a later one.
    public private(set) var changingKey: Set<AdviceProviderID> = []
    /// Why the last pasted key was not saved. Kept here because the Keychain
    /// can answer after the user has left the screen that saved it.
    public private(set) var saveFailures: [AdviceProviderID: String] = [:]
    /// The latest finished check per provider, with the model it asked about.
    private var keyChecks: [AdviceProviderID: (model: String, result: KeyCheckResult)] = [:]
    /// The check in flight per provider, with its model. Saving or removing the key drops the
    /// entry, so an answer about the old key is not shown for the new one.
    private var checking: [AdviceProviderID: (id: UUID, model: String)] = [:]
    public var preferences: AdvicePreferences {
        didSet { if preferences != oldValue { preferencesStore.save(preferences) } }
    }

    /// Providers whose model the user is typing. Without it the menu would
    /// jump back, and the field vanish, whenever the text is empty or passes
    /// through a listed model's ID.
    private var typesModel: Set<AdviceProviderID> = []

    /// Called after advice changes, so the table can show and sort the new risks.
    var onAdviceChange: (() -> Void)?

    private var builtInChecked: Set<URL> = []
    /// The latest key operation per provider, so an older check that ends
    /// late cannot replace the status a newer one set.
    private var keyOperations: [AdviceProviderID: Int] = [:]
    /// The subjects behind `pendingRequest`, kept to compare with later scans.
    private var pendingSubjects: [URL: AdviceSubject] = [:]
    /// The send in flight, tagged so a late finish of an older one cannot clear it.
    private var sending: (id: UUID, items: [URL], task: Task<Void, Never>)?
    private var analysisRun: (id: UUID, task: Task<Void, Never>)?
    /// The items of the last analysis that have no answer from it.
    private var unanswered: Set<URL> = []
    /// Requests the user stopped. Their outcome is dropped, not shown as a failure.
    private var stopped: Set<UUID> = []
    /// The latest highlight per item, so an older timer cannot end a newer one.
    private var highlightTokens: [URL: UUID] = [:]
    private let highlightDuration: Duration
    /// How long a part of an analysis waits each time the provider reports
    /// too many requests, before the same part is sent again.
    private let rateLimitDelays: [Duration]
    /// Few at a time, to stay within the limits of a new account.
    private static let partsAtOnce = 2

    public init(
        engine: any AdviceEngine,
        keyStore: any AdviceKeyStore,
        preferencesStore: any AdvicePreferencesStore = UserDefaultsAdvicePreferences(),
        highlightDuration: Duration = .seconds(2),
        rateLimitDelays: [Duration] = [.seconds(15), .seconds(30), .seconds(60)]
    ) {
        self.engine = engine
        self.keyStore = keyStore
        self.preferencesStore = preferencesStore
        self.preferences = preferencesStore.load()
        self.highlightDuration = highlightDuration
        self.rateLimitDelays = rateLimitDelays
    }

    public var providers: [AdviceProvider] { engine.providers }

    public var selectedProvider: AdviceProvider? {
        providers.first { $0.id == preferences.provider } ?? providers.first
    }

    public func model(for provider: AdviceProvider) -> String {
        let typed = preferences.models[provider.id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return typed.isEmpty ? provider.defaultModel : typed
    }

    /// A model the menu does not list is shown as "Other…" with its text, never replaced.
    func modelChoice(for provider: AdviceProvider) -> AdviceModelChoice {
        let current = model(for: provider)
        guard !typesModel.contains(provider.id),
              AdviceModelList.models(for: provider).all.contains(where: { $0.id == current }) else { return .other }
        return .listed(current)
    }

    /// Choosing "Other…" keeps the current model until the user types another.
    func chooseModel(_ choice: AdviceModelChoice, for provider: AdviceProvider) {
        switch choice {
        case .listed(let id):
            typesModel.remove(provider.id)
            preferences.models[provider.id] = id
        case .other:
            typesModel.insert(provider.id)
        }
    }

    /// Stores the text of the "Other…" field. Empty text means the default.
    func typeModel(_ text: String, for provider: AdviceProvider) {
        // A saved unlisted model opens the field without a menu choice.
        typesModel.insert(provider.id)
        preferences.models[provider.id] = text.isEmpty ? nil : text
    }

    // MARK: Built-in rules

    /// Applies the built-in rules to items not checked since the last
    /// result, and marks an answer outdated when its item changed since it
    /// was asked about. Returns whether any advice changed.
    ///
    /// The answer check runs every time, not once per result: it reads no
    /// files, and a folder can be listed in several categories with a size
    /// for each, so it can only compare when the category it was asked
    /// about is listed.
    @discardableResult
    func checkBuiltIn(_ subjects: [AdviceSubject]) -> Bool {
        var changed = false
        for subject in subjects {
            var updated = advice[subject.url] ?? ItemAdvice()
            if builtInChecked.insert(subject.url).inserted {
                updated.builtIn = engine.builtInAdvice(for: subject)
            }
            if let asked = updated.answeredSubject, asked.categoryName == subject.categoryName {
                updated.answerOutdated = !asked.describesSameItem(as: subject)
            }
            if updated != advice[subject.url] ?? ItemAdvice() {
                advice[subject.url] = updated
                changed = true
            }
        }
        return changed
    }

    /// A new scan result: rules are applied again, since an item at the same
    /// path may now be a different kind of thing.
    func resultReplaced() {
        builtInChecked = []
    }

    /// Applies the rules again to items the user is looking at, because the
    /// app that owns an item may have started or quit since it was listed.
    func refreshBuiltIn(_ subjects: [AdviceSubject]) {
        builtInChecked.subtract(subjects.map(\.url))
        if checkBuiltIn(subjects) { onAdviceChange?() }
    }

    // MARK: Asking a provider

    /// Prepares a request for the items and shows it for confirmation.
    /// Nothing is sent.
    public func prepareRequest(for subjects: [AdviceSubject]) {
        guard let provider = selectedProvider else {
            prepareFailure = "No provider is available."
            return
        }
        do {
            show(try engine.prepare(subjects, provider: provider.id, model: model(for: provider), prompt: preferences.prompt), for: subjects)
        } catch {
            prepareFailure = error.message
        }
    }

    /// Prepares one request for all these items and shows it for
    /// confirmation. Nothing is sent.
    public func prepareAnalysis(for subjects: [AdviceSubject]) async {
        guard !isPreparingAnalysis, analysis?.isRunning != true, pendingRequest == nil else { return }
        guard let provider = selectedProvider else {
            prepareFailure = "No provider is available."
            return
        }
        guard !subjects.isEmpty else {
            prepareFailure = "There is nothing to analyze. Items in system folders and items you moved to the Trash are left out."
            return
        }
        isPreparingAnalysis = true
        defer { isPreparingAnalysis = false }
        let prompt = preferences.prompt
        do {
            var request = try await engine.prepareAnalysis(subjects, provider: provider.id, model: model(for: provider), prompt: prompt)
            // The user may have asked about a single item meanwhile, and
            // changed the prompt there.
            guard pendingRequest == nil else { return }
            if preferences.prompt != prompt { request = try engine.replacingPrompt(of: request, with: preferences.prompt) }
            show(request, for: subjects)
        } catch {
            prepareFailure = error.message
        }
    }

    private func show(_ request: AdviceRequestPreview, for subjects: [AdviceSubject]) {
        promptDraft = preferences.prompt ?? engine.suggestedPrompt
        promptProblem = nil
        pendingSubjects = Dictionary(subjects.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
        pendingRequest = request
    }

    var usesSuggestedPrompt: Bool { promptDraft == engine.suggestedPrompt }

    func useSuggestedPrompt() { usePrompt(engine.suggestedPrompt) }

    /// Puts the text of the prompt field into the request the sheet shows,
    /// and keeps it for the next requests. An empty field sends no prompt
    /// this time, and the suggested one is offered again next time.
    func usePrompt(_ text: String) {
        guard let request = pendingRequest, sendState != .sending, text != promptDraft else { return }
        promptDraft = text
        do {
            pendingRequest = try engine.replacingPrompt(of: request, with: text)
            promptProblem = nil
            let isOwn = !usesSuggestedPrompt && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            preferences.prompt = isOwn ? text : nil
        } catch {
            promptProblem = error.message
        }
    }

    /// Sends the request with this id and instruction, which must be the ones
    /// the sheet shows. Called only by the sheet's Send button.
    public func confirmSend(_ requestID: UUID, instruction: String) {
        guard let request = pendingRequest, request.id == requestID, request.instruction == instruction, promptProblem == nil,
              !request.isEmpty, sendState != .sending else { return }
        let items = Set(request.sentItems)
        let subjects = pendingSubjects
        if request.isAnalysis {
            guard analysis?.isRunning != true else { return }
            startAskingAbout(items)
            startAnalysis(request, subjects: subjects)
            pendingRequest = nil
            return
        }
        sendState = .sending
        startAskingAbout(items)
        let task = Task {
            let outcome: Result<[URL: AdviceVerdict], AdviceFailure>
            do throws(AdviceFailure) {
                outcome = .success(try await engine.send(request, part: 0))
            } catch {
                outcome = .failure(error)
            }
            finish(request, subjects: subjects, outcome)
        }
        sending = (request.id, request.sentItems, task)
    }

    private func startAskingAbout(_ items: Set<URL>) {
        asking.formUnion(items)
        for url in items { failures[url] = nil }
    }

    /// Closes the sheet. A request that is being sent is cancelled, and
    /// whatever it returns later is dropped.
    public func cancelRequest() {
        if let sending {
            stopped.insert(sending.id)
            sending.task.cancel()
            self.sending = nil
            // Stop means the app no longer waits, whenever the engine returns.
            asking.subtract(sending.items)
        }
        pendingRequest = nil
    }

    private func finish(_ request: AdviceRequestPreview, subjects: [URL: AdviceSubject], _ outcome: Result<[URL: AdviceVerdict], AdviceFailure>) {
        if sending?.id == request.id { sending = nil }
        // A stopped request already left `asking`; its items may belong to a
        // newer request by now.
        guard stopped.remove(request.id) == nil else { return }
        asking.subtract(request.sentItems)
        switch outcome {
        case .success(let answers):
            if pendingRequest?.id == request.id { pendingRequest = nil }
            keep(answers, for: request.sentItems, subjects: subjects)
        case .failure(let failure):
            if pendingRequest?.id == request.id { sendState = .failed(failure.message) }
            note(failure, for: request.sentItems, provider: request.provider.id)
        }
    }

    /// Keeps the answers for the items that were sent, and returns which had one.
    @discardableResult
    private func keep(_ answers: [URL: AdviceVerdict], for items: [URL], subjects: [URL: AdviceSubject]) -> Set<URL> {
        var answered: Set<URL> = []
        // Only items that were sent can have an answer; a sent item
        // without one is reported, never left looking unasked.
        for url in items {
            guard let verdict = answers[url] else {
                failures[url] = "No answer came back for this item. Ask again to retry."
                continue
            }
            var updated = advice[url] ?? ItemAdvice()
            updated.answer = verdict
            updated.answeredSubject = subjects[url]
            updated.answerOutdated = false
            advice[url] = updated
            unanswered.remove(url)
            answered.insert(url)
        }
        highlight(answered)
        onAdviceChange?()
        return answered
    }

    private func note(_ failure: AdviceFailure, for items: [URL], provider: AdviceProviderID) {
        for url in items { failures[url] = failure.message }
        if case .missingKey(let provider) = failure { keyStatus[provider] = .missing }
        // A check that passed earlier no longer holds.
        if case .refusedKey = failure { keyChecks[provider] = nil }
    }

    // MARK: Analyzing the whole scan

    private func startAnalysis(_ request: AdviceRequestPreview, subjects: [URL: AdviceSubject]) {
        let items = request.sentItems
        analysis = Analysis(providerName: request.provider.name, total: items.count)
        unanswered = Set(items)
        analysisRun = (request.id, Task { await runAnalysis(request, subjects: subjects) })
    }

    private func runAnalysis(_ request: AdviceRequestPreview, subjects: [URL: AdviceSubject]) async {
        var waiting = Array(request.parts.indices)
        var failedParts = 0
        /// Parts in a row that the provider still refused after every wait.
        var limitedParts = 0
        /// Set when going on would only repeat the same failure.
        var ending: AdviceFailure?
        await withTaskGroup(of: (part: Int, outcome: Result<[URL: AdviceVerdict], AdviceFailure>).self) { group in
            func startNext() {
                guard !waiting.isEmpty else { return }
                let part = waiting.removeFirst()
                group.addTask { [engine, rateLimitDelays] in
                    (part, await Self.send(request, part: part, with: engine, delays: rateLimitDelays) { [weak self] waiting in
                        await self?.noteWaiting(waiting, in: request.id)
                    })
                }
            }
            for _ in 0..<Self.partsAtOnce { startNext() }
            while let (part, outcome) = await group.next() {
                // After Stop, whatever still arrives is dropped.
                guard analysisRun?.id == request.id else { continue }
                let items = request.parts[part].items
                asking.subtract(items)
                switch outcome {
                case .success(let answers):
                    limitedParts = 0
                    let answered = keep(answers, for: items, subjects: subjects)
                    analysis?.answered += answered.count
                    if answered.count < items.count {
                        analysis?.failed += items.count - answered.count
                        noteAnalysisFailure("No answer came back for some items.")
                    }
                case .failure(let failure):
                    failedParts += 1
                    if case .rateLimited = failure { limitedParts += 1 } else { limitedParts = 0 }
                    // A part cancelled because of an earlier failure repeats that one.
                    let failure = ending ?? failure
                    note(failure, for: items, provider: request.provider.id)
                    analysis?.failed += items.count
                    noteAnalysisFailure(failure.message)
                    let concernsEveryPart = switch failure {
                    case .missingKey, .invalidKey, .refusedKey: true
                    case .tooManyItems, .rateLimited, .failed:
                        limitedParts == Self.partsAtOnce || analysis?.answered == 0 && failedParts == Self.partsAtOnce
                    }
                    if concernsEveryPart, ending == nil {
                        ending = failure
                        group.cancelAll()
                        for part in waiting {
                            let items = request.parts[part].items
                            asking.subtract(items)
                            note(failure, for: items, provider: request.provider.id)
                            analysis?.failed += items.count
                        }
                        waiting = []
                    }
                }
                startNext()
            }
        }
        guard analysisRun?.id == request.id else { return }
        analysisRun = nil
        analysis?.phase = .finished
    }

    /// Keeps the first failure. The check comes before the write, because
    /// reading `analysis` inside an assignment to it is an access conflict,
    /// which ends the app.
    private func noteAnalysisFailure(_ message: String) {
        if analysis?.failure == nil { analysis?.failure = message }
    }

    /// Sends one part, and sends the same part again after a wait when the
    /// provider reports too many requests.
    @concurrent
    nonisolated private static func send(
        _ request: AdviceRequestPreview, part: Int, with engine: any AdviceEngine, delays: [Duration],
        onWait: @Sendable (Bool) async -> Void
    ) async -> Result<[URL: AdviceVerdict], AdviceFailure> {
        var delays = delays[...]
        while true {
            do throws(AdviceFailure) {
                return .success(try await engine.send(request, part: part))
            } catch {
                guard case .rateLimited = error, let delay = delays.popFirst() else { return .failure(error) }
                await onWait(true)
                let waited: Void? = try? await Task.sleep(for: delay)
                await onWait(false)
                if waited == nil { return .failure(error) }
            }
        }
    }

    private func noteWaiting(_ isWaiting: Bool, in run: UUID) {
        guard analysisRun?.id == run else { return }
        analysis?.waiting += isWaiting ? 1 : -1
    }

    /// Stops waiting for answers and sends no further part. Answers that
    /// already arrived are kept.
    public func stopAnalysis() {
        guard let run = analysisRun else { return }
        analysisRun = nil
        run.task.cancel()
        asking.subtract(unanswered)
        analysis?.phase = .stopped
    }

    /// Hides the line about an analysis that is no longer running.
    public func dismissAnalysis() {
        guard analysis?.isRunning != true else { return }
        analysis = nil
        unanswered = []
    }

    /// Prepares a new request, to be confirmed again, for the items the last
    /// analysis left without an answer.
    /// `subjects` are the items as they are listed now, so one that was
    /// moved or changed since is not asked about as it was.
    public func prepareAnalysisOfTheRest(of subjects: [AdviceSubject]) async {
        await prepareAnalysis(for: subjects.filter { unanswered.contains($0.url) })
    }

    var hasUnanswered: Bool { !unanswered.isEmpty }

    private func highlight(_ items: Set<URL>) {
        let token = UUID()
        for url in items { highlightTokens[url] = token }
        justAnswered.formUnion(items)
        let duration = highlightDuration
        Task {
            try? await Task.sleep(for: duration)
            for url in items where highlightTokens[url] == token {
                highlightTokens[url] = nil
                justAnswered.remove(url)
            }
        }
    }

    // MARK: Keys

    // Every key operation runs off the main actor, because the Keychain can
    // wait for the user to answer a prompt.

    public func refreshKeyStatus() async {
        for provider in AdviceProviderID.allCases {
            let operation = startKeyOperation(for: provider)
            let status: KeyStatus
            do {
                status = try await Self.inBackground { [keyStore] () throws(AdviceFailure) in try keyStore.hasKey(for: provider) } ? .saved : .missing
            } catch {
                status = .failed(error.message)
            }
            if keyOperations[provider] == operation { keyStatus[provider] = status }
        }
    }

    private func startKeyOperation(for provider: AdviceProviderID) -> Int {
        keyOperations[provider, default: 0] += 1
        return keyOperations[provider, default: 0]
    }

    @concurrent
    nonisolated private static func inBackground<T: Sendable>(_ work: @Sendable () throws(AdviceFailure) -> T) async throws(AdviceFailure) -> T {
        try work()
    }

    /// Stores a pasted key and returns `nil`, or returns why it was not
    /// saved; the status of a key saved earlier is unchanged then. The text
    /// is not kept here.
    public func saveKey(_ text: String, for provider: AdviceProviderID) async -> String? {
        guard changingKey.insert(provider).inserted else { return "Another change to this key is still in progress." }
        defer { changingKey.remove(provider) }
        saveFailures[provider] = nil
        do {
            try await Self.inBackground { [keyStore] () throws(AdviceFailure) in try keyStore.saveKey(text, for: provider) }
            _ = startKeyOperation(for: provider)
            forgetCheck(for: provider)
            keyStatus[provider] = .saved
            return nil
        } catch {
            saveFailures[provider] = error.message
            return error.message
        }
    }

    func dismissSaveFailure(for provider: AdviceProviderID) {
        saveFailures[provider] = nil
    }

    public func deleteKey(for provider: AdviceProviderID) async {
        guard changingKey.insert(provider).inserted else { return }
        defer { changingKey.remove(provider) }
        saveFailures[provider] = nil
        let status: KeyStatus
        do {
            try await Self.inBackground { [keyStore] () throws(AdviceFailure) in try keyStore.deleteKey(for: provider) }
            status = .missing
        } catch {
            status = .failed(error.message)
        }
        _ = startKeyOperation(for: provider)
        forgetCheck(for: provider)
        keyStatus[provider] = status
    }

    // MARK: Checking a key

    /// The last check, if it was about the model chosen now.
    func keyCheck(for provider: AdviceProvider) -> KeyCheckResult? {
        guard let last = keyChecks[provider.id], last.model == model(for: provider) else { return nil }
        return last.result
    }

    /// Whether a check about the model chosen now is running.
    func isCheckingKey(for provider: AdviceProvider) -> Bool { checking[provider.id]?.model == model(for: provider) }

    /// Stores a pasted key and checks it at once. `saved` runs between the
    /// two; after a failure to save, neither it nor the check does.
    func saveAndCheckKey(_ text: String, for provider: AdviceProvider, saved: () -> Void) async {
        guard await saveKey(text, for: provider.id) == nil else { return }
        saved()
        await checkKey(for: provider)
    }

    /// Asks the provider whether the saved key works with the chosen model.
    /// Called only when the user presses a button that says it checks the key,
    /// or Return in the key box, which does the same as Save and Check.
    /// It replaces a running check about another model.
    func checkKey(for provider: AdviceProvider) async {
        guard !isCheckingKey(for: provider), !changingKey.contains(provider.id) else { return }
        let id = UUID()
        let model = model(for: provider)
        checking[provider.id] = (id, model)
        keyChecks[provider.id] = nil
        let result: KeyCheckResult
        do {
            result = .checked(try await engine.checkKey(for: provider.id, model: model))
        } catch .missingKey {
            guard checking[provider.id]?.id == id else { return }
            forgetCheck(for: provider.id)
            _ = startKeyOperation(for: provider.id)
            keyStatus[provider.id] = .missing
            return
        } catch {
            result = .failed(error.message)
        }
        guard checking[provider.id]?.id == id else { return }
        checking[provider.id] = nil
        keyChecks[provider.id] = (model, result)
    }

    private func forgetCheck(for provider: AdviceProviderID) {
        checking[provider] = nil
        keyChecks[provider] = nil
    }
}
