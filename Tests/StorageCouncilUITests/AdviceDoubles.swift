import Foundation
import Synchronization
@testable import StorageCouncilUI

/// An engine that judges by file name and records what it is asked. It
/// never opens a connection.
final class FakeAdviceEngine: AdviceEngine {
    struct Calls {
        var builtIn: [URL] = []
        var prepared: [[AdviceSubject]] = []
        var sent: [UUID] = []
        var sawCancellation = false
        /// Sends that returned answers.
        var returned = 0
        /// Key checks, as "provider model".
        var keyChecks: [String] = []
    }

    let providers: [AdviceProvider]
    /// Built-in risk by file name.
    let rules: [String: AdviceRisk]
    /// Answer risk by file name; a name missing here gets no answer.
    let answers: [String: AdviceRisk]
    /// Names the privacy filter would keep on the Mac.
    let privateNames: Set<String>
    let sendFailure: AdviceFailure?
    let prepareFailure: AdviceFailure?
    /// Makes `send` wait until it is cancelled.
    let waitsForCancellation: Bool
    /// Holds the first send, ignoring cancellation, until `releaseFirstSend()`.
    let holdsFirstSend: Bool
    /// Answers that name items the request did not send.
    let unsentAnswers: [URL]
    /// The outcome of each key check, in order; the last one repeats.
    let keyChecks: [Result<AdviceKeyCheck, AdviceFailure>]
    /// Holds the first key check until `releaseFirstKeyCheck()`.
    let holdsFirstKeyCheck: Bool
    private let firstKeyCheckReleased = Mutex(false)
    private let firstSendReleased = Mutex(false)
    let answerDate = Date(timeIntervalSince1970: 1_800_000_000)
    private let calls = Mutex(Calls())

    init(
        providers: [AdviceProvider] = [
            AdviceProvider(id: .anthropic, name: "Anthropic Claude", defaultModel: "claude-test-default"),
            AdviceProvider(id: .openAI, name: "OpenAI", defaultModel: "openai-test-default"),
        ],
        rules: [String: AdviceRisk] = [:],
        answers: [String: AdviceRisk] = [:],
        privateNames: Set<String> = [],
        sendFailure: AdviceFailure? = nil,
        prepareFailure: AdviceFailure? = nil,
        waitsForCancellation: Bool = false,
        holdsFirstSend: Bool = false,
        unsentAnswers: [URL] = [],
        keyChecks: [Result<AdviceKeyCheck, AdviceFailure>] = [.success(.works)],
        holdsFirstKeyCheck: Bool = false
    ) {
        self.keyChecks = keyChecks
        self.holdsFirstKeyCheck = holdsFirstKeyCheck
        self.providers = providers
        self.holdsFirstSend = holdsFirstSend
        self.unsentAnswers = unsentAnswers
        self.rules = rules
        self.answers = answers
        self.privateNames = privateNames
        self.sendFailure = sendFailure
        self.prepareFailure = prepareFailure
        self.waitsForCancellation = waitsForCancellation
    }

    var recorded: Calls { calls.withLock { $0 } }

    func releaseFirstSend() {
        firstSendReleased.withLock { $0 = true }
    }

    func releaseFirstKeyCheck() {
        firstKeyCheckReleased.withLock { $0 = true }
    }

    func checkKey(for provider: AdviceProviderID, model: String) async throws(AdviceFailure) -> AdviceKeyCheck {
        let count = calls.withLock { calls in
            calls.keyChecks.append("\(provider.rawValue) \(model)")
            return calls.keyChecks.count
        }
        if holdsFirstKeyCheck && count == 1 {
            while !firstKeyCheckReleased.withLock({ $0 }) { await Task.yield() }
        }
        return try keyChecks[min(count, keyChecks.count) - 1].get()
    }

    func builtInAdvice(for subject: AdviceSubject) -> BuiltInAdvice? {
        calls.withLock { $0.builtIn.append(subject.url) }
        guard let risk = rules[subject.url.lastPathComponent] else { return nil }
        return BuiltInAdvice(
            verdict: AdviceVerdict(risk: risk, reason: "Rule reason for \(subject.url.lastPathComponent).",
                                   source: .builtInRule(id: "test.rule", title: "Test rule")),
            recovery: .downloadable,
            owner: "Test App")
    }

    func prepare(_ subjects: [AdviceSubject], provider: AdviceProviderID, model: String) throws(AdviceFailure) -> AdviceRequestPreview {
        calls.withLock { $0.prepared.append(subjects) }
        if let prepareFailure { throw prepareFailure }
        let sent = subjects.filter { !privateNames.contains($0.url.lastPathComponent) }
        let rows = sent.enumerated().map { index, subject in
            AdviceRequestPreview.Row(id: index, name: subject.url.lastPathComponent, path: "~/\(subject.url.lastPathComponent)",
                                     isFolder: subject.isFolder, sizeBytes: subject.sizeBytes, modified: nil, created: nil)
        }
        return AdviceRequestPreview(
            provider: providers.first { $0.id == provider }!,
            model: model,
            instruction: "Test instruction.",
            rows: rows,
            serializedRows: rows.map(\.path).joined(separator: "\n"),
            excluded: subjects.filter { privateNames.contains($0.url.lastPathComponent) }.map { .init(url: $0.url, reason: "Private app data") },
            sentItems: sent.map(\.url),
            request: sent.map(\.url))
    }

    func send(_ preview: AdviceRequestPreview) async throws(AdviceFailure) -> [URL: AdviceVerdict] {
        let isFirst = calls.withLock { calls in
            calls.sent.append(preview.id)
            return calls.sent.count == 1
        }
        if holdsFirstSend && isFirst {
            while !firstSendReleased.withLock({ $0 }) { await Task.yield() }
        } else if waitsForCancellation {
            while !Task.isCancelled { await Task.yield() }
            calls.withLock { $0.sawCancellation = true }
            throw .failed("The request was cancelled.")
        }
        if let sendFailure { throw sendFailure }
        var verdicts: [URL: AdviceVerdict] = [:]
        for url in preview.sentItems {
            guard let risk = answers[url.lastPathComponent] else { continue }
            verdicts[url] = AdviceVerdict(risk: risk, reason: "Answer for \(url.lastPathComponent).",
                                          source: .provider(name: preview.provider.name, model: preview.model, date: answerDate),
                                          confidence: .medium)
        }
        calls.withLock { $0.returned += 1 }
        for url in unsentAnswers {
            verdicts[url] = AdviceVerdict(risk: .low, reason: "Not asked.", source: .provider(name: preview.provider.name, model: preview.model, date: answerDate))
        }
        return verdicts
    }
}

/// Keeps keys in memory and hides them from reflection, so a test that
/// dumps the model searches the model and not this store.
final class FakeKeyStore: AdviceKeyStore, CustomReflectable {
    private let keys = Mutex([AdviceProviderID: String]())
    var failure: AdviceFailure?

    init(saved: [AdviceProviderID] = []) {
        keys.withLock { stored in
            for provider in saved { stored[provider] = "saved-before-the-test" }
        }
    }

    var customMirror: Mirror { Mirror(self, children: []) }

    func storedKey(for provider: AdviceProviderID) -> String? {
        keys.withLock { $0[provider] }
    }

    func hasKey(for provider: AdviceProviderID) throws(AdviceFailure) -> Bool {
        if let failure { throw failure }
        return keys.withLock { $0[provider] != nil }
    }

    func saveKey(_ text: String, for provider: AdviceProviderID) throws(AdviceFailure) {
        if let failure { throw failure }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(" ") else { throw .invalidKey }
        keys.withLock { $0[provider] = trimmed }
    }

    func deleteKey(for provider: AdviceProviderID) throws(AdviceFailure) {
        if let failure { throw failure }
        _ = keys.withLock { $0.removeValue(forKey: provider) }
    }
}

extension FakeKeyStore: @unchecked Sendable {}

/// Holds every check, and the save of `heldKey`, until `release()`. Checks
/// then report no key.
final class SlowKeyStore: AdviceKeyStore {
    static let heldKey = "sk-held"
    private let checking = Mutex(false)
    private let changes = Mutex<[String]>([])
    private let released = Mutex(false)

    var isChecking: Bool { checking.withLock { $0 } }
    func release() { released.withLock { $0 = true } }

    /// Saved keys and "removed", in the order they were asked for.
    var recordedChanges: [String] { changes.withLock { $0 } }

    private func wait() {
        let deadline = ContinuousClock.now + .seconds(5)
        while !released.withLock({ $0 }), ContinuousClock.now < deadline { usleep(1_000) }
    }

    func hasKey(for provider: AdviceProviderID) throws(AdviceFailure) -> Bool {
        checking.withLock { $0 = true }
        wait()
        return false
    }

    func saveKey(_ text: String, for provider: AdviceProviderID) throws(AdviceFailure) {
        changes.withLock { $0.append(text) }
        if text == Self.heldKey { wait() }
    }

    func deleteKey(for provider: AdviceProviderID) throws(AdviceFailure) {
        changes.withLock { $0.append("removed") }
    }
}

final class InMemoryPreferences: AdvicePreferencesStore {
    private let stored: Mutex<AdvicePreferences>

    init(_ preferences: AdvicePreferences = AdvicePreferences()) {
        stored = Mutex(preferences)
    }

    var current: AdvicePreferences { stored.withLock { $0 } }

    func load() -> AdvicePreferences { current }

    func save(_ preferences: AdvicePreferences) {
        stored.withLock { $0 = preferences }
    }
}

extension AdvisorModel {
    /// Presses Send on the sheet that shows the pending request.
    func sendPending() {
        if let id = pendingRequest?.id { confirmSend(id) }
    }
}
