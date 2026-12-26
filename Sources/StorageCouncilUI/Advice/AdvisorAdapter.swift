import AppKit
import Foundation
import StorageCouncilAdvisor

// Connects the advisor screens to the advisor module. This is the only file
// in the UI that knows both sets of types.

/// The advisor module behind the interface the screens use.
struct AdvisorAdapter: AdviceEngine {
    private let rules: RuleEngine
    private let preparer: RequestPreparer
    private let service: AdvisorService

    init(rules: RuleEngine, preparer: RequestPreparer, transport: any HTTPTransport, keyStore: any APIKeyStore,
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.rules = rules
        self.preparer = preparer
        service = AdvisorService(transport: StoppableTransport(base: transport), keyStore: keyStore, now: now)
    }

    var providers: [AdviceProvider] {
        AdviceProviderID.allCases.map(Self.provider)
    }

    func builtInAdvice(for subject: AdviceSubject) -> BuiltInAdvice? {
        guard let advice = rules.advise(for: AdvisorItem(subject)) else { return nil }
        return BuiltInAdvice(
            verdict: AdviceVerdict(
                risk: AdviceRisk(advice.verdict.risk),
                reason: advice.verdict.reason,
                source: .builtInRule(id: advice.rule.id, title: advice.rule.title)),
            recovery: AdviceRecovery(advice.rule.recovery),
            owner: advice.rule.owner?.name,
            runningNote: advice.runningNote,
            project: advice.project.map(AdviceProject.init))
    }

    var suggestedPrompt: String { AdvisorInstruction.suggestedPrompt }

    func prepare(_ subjects: [AdviceSubject], provider: AdviceProviderID, model: String, prompt: String?) throws(AdviceFailure) -> AdviceRequestPreview {
        do {
            let prepared = try preparer.prepare(items: subjects.map(AdvisorItem.init), provider: ProviderID(provider), model: model, prompt: prompt)
            return Self.preview([prepared], excluded: prepared.excluded, of: subjects, isAnalysis: false)
        } catch {
            throw AdviceFailure(error)
        }
    }

    /// Off the main actor, because it reads dates and project records for
    /// every item of the scan's lists.
    @concurrent
    func prepareAnalysis(_ subjects: [AdviceSubject], provider: AdviceProviderID, model: String, prompt: String?) async throws(AdviceFailure) -> AdviceRequestPreview {
        do {
            let prepared = try preparer.prepareAnalysis(items: subjects.map(AdvisorItem.init), provider: ProviderID(provider), model: model, prompt: prompt)
            guard !prepared.requests.isEmpty else {
                // A request without rows still names its provider and shows why nothing can be sent.
                let empty = try preparer.prepare(items: [], provider: ProviderID(provider), model: model, prompt: prompt)
                return Self.preview([empty], excluded: prepared.excluded, of: subjects, isAnalysis: true)
            }
            return Self.preview(prepared.requests, excluded: prepared.excluded, of: subjects, isAnalysis: true)
        } catch {
            throw AdviceFailure(error)
        }
    }

    func replacingPrompt(of preview: AdviceRequestPreview, with prompt: String?) throws(AdviceFailure) -> AdviceRequestPreview {
        guard let requests = preview.request as? [PreparedRequest] else { throw Self.mismatch }
        do {
            let replaced = try preparer.replacingPrompt(of: requests, with: prompt)
            return preview.replacing(instruction: replaced[0].instruction, request: replaced)
        } catch {
            throw AdviceFailure(error)
        }
    }

    /// `requests` is never empty and its members share provider, model and instruction.
    private static func preview(_ requests: [PreparedRequest], excluded: [ExcludedItem], of subjects: [AdviceSubject], isAnalysis: Bool) -> AdviceRequestPreview {
        let urls = Dictionary(subjects.map { (AdvisorItem($0).path, $0.url) }, uniquingKeysWith: { first, _ in first })
        func url(_ item: AdvisorItem) -> URL { urls[item.path] ?? URL(filePath: item.path) }
        return AdviceRequestPreview(
            provider: provider(AdviceProviderID(requests[0].provider)),
            model: requests[0].model,
            instruction: requests[0].instruction,
            rows: AdviceRequestPreview.Row.numbered(requests),
            parts: requests.map { .init(serializedRows: $0.serializedRows, items: $0.includedItems.map(url)) },
            excluded: excluded.map { .init(url: url($0.item), reason: $0.reason.explanation) },
            isAnalysis: isAnalysis,
            request: requests)
    }

    private static let mismatch = AdviceFailure.failed("The request shown is not the one that was prepared, so nothing was sent. Cancel and ask again.")

    /// Off the main actor, because reading the key can wait for the user to
    /// answer a Keychain prompt.
    @concurrent
    func send(_ preview: AdviceRequestPreview, part: Int) async throws(AdviceFailure) -> [URL: AdviceVerdict] {
        guard let requests = preview.request as? [PreparedRequest], preview.shows(requests), requests.indices.contains(part) else {
            throw Self.mismatch
        }
        let verdicts: [Verdict]
        do {
            verdicts = try await service.send(requests[part])
        } catch {
            throw AdviceFailure(error)
        }
        // One verdict per row, in row order, which is the order of the part's items.
        return Dictionary(zip(preview.parts[part].items, verdicts.map(AdviceVerdict.init)), uniquingKeysWith: { first, _ in first })
    }

    /// Off the main actor for the same reason as `send`.
    @concurrent
    func checkKey(for provider: AdviceProviderID, model: String) async throws(AdviceFailure) -> AdviceKeyCheck {
        do {
            return AdviceKeyCheck(try await service.checkKey(for: ProviderID(provider), model: model))
        } catch {
            throw AdviceFailure(error)
        }
    }

    private static func provider(_ id: AdviceProviderID) -> AdviceProvider {
        let provider = ProviderID(id)
        return AdviceProvider(id: id, name: provider.displayName, defaultModel: provider.defaultModel)
    }
}

/// Sends nothing once the user has pressed Stop. Reading the key can wait on a
/// Keychain prompt, so Stop can come after Send and before the network is used.
private struct StoppableTransport: HTTPTransport {
    let base: any HTTPTransport

    func send(_ request: HTTPRequest) async throws(TransportFailure) -> HTTPResponse {
        guard !Task.isCancelled else { throw .cancelled }
        return try await base.send(request)
    }
}

/// The advisor module's key store behind the interface the settings use.
struct AdvisorKeyStoreAdapter: AdviceKeyStore {
    let store: any APIKeyStore

    func hasKey(for provider: AdviceProviderID) throws(AdviceFailure) -> Bool {
        do {
            return try store.key(for: ProviderID(provider)) != nil
        } catch {
            throw AdviceFailure(error)
        }
    }

    func saveKey(_ text: String, for provider: AdviceProviderID) throws(AdviceFailure) {
        guard let key = APIKey(text) else { throw .invalidKey }
        do {
            try store.save(key, for: ProviderID(provider))
        } catch {
            throw AdviceFailure(error)
        }
    }

    func deleteKey(for provider: AdviceProviderID) throws(AdviceFailure) {
        do {
            try store.deleteKey(for: ProviderID(provider))
        } catch {
            throw AdviceFailure(error)
        }
    }
}

struct WorkspaceRunningApps: RunningAppChecker {
    func isRunning(bundleIdentifier: String) -> Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).contains { !$0.isTerminated }
    }
}

/// Tells macOS's own files from the user's, for the lists.
public struct SystemItemCheck: Sendable {
    let isSystemItem: @Sendable (URL) -> Bool

    /// Treats no item as a system file.
    public static let none = SystemItemCheck { _ in false }

    public static func production() -> SystemItemCheck {
        let filter = SystemItemFilter()
        return SystemItemCheck { filter.isSystemItem(path: $0.path(percentEncoded: false)) }
    }
}

extension AdvisorModel {
    /// The built-in rules for this user's home folder, both providers over
    /// the network, and keys in the Keychain. Tests never call this.
    public static func production() -> AdvisorModel {
        let keys = KeychainKeyStore()
        let projects = GitProjectFinder()
        return AdvisorModel(
            engine: AdvisorAdapter(
                rules: RuleEngine(runningApps: WorkspaceRunningApps(), projects: projects),
                preparer: RequestPreparer(projects: projects),
                transport: URLSessionTransport(),
                keyStore: keys),
            keyStore: AdvisorKeyStoreAdapter(store: keys))
    }
}

extension AdviceRequestPreview {
    /// Whether everything the sheet shows is what sending `requests` transmits.
    fileprivate func shows(_ requests: [PreparedRequest]) -> Bool {
        requests.allSatisfy { ProviderID(provider.id) == $0.provider && model == $0.model && instruction == $0.instruction }
            && parts.map(\.serializedRows) == requests.map(\.serializedRows)
            && rows == Row.numbered(requests)
            && parts.map { $0.items.map { $0.path(percentEncoded: false) } } == requests.map { $0.includedItems.map(\.path) }
    }
}

extension AdviceRequestPreview.Row {
    /// The rows of all requests. Each request numbers its rows from 0, so
    /// the table needs numbers of its own.
    fileprivate static func numbered(_ requests: [PreparedRequest]) -> [Self] {
        requests.flatMap(\.rows).enumerated().map { Self($1, id: $0) }
    }

    private init(_ row: RequestRow, id: Int) {
        self.init(id: id, name: row.name, path: row.path, isFolder: row.kind == .folder,
                  sizeBytes: row.sizeBytes, modified: row.modified, created: row.created,
                  project: row.project.map {
                      AdviceProject(name: $0.name, isOnGitHub: $0.onGitHub, lastActivity: $0.lastActivity,
                                    mayHaveUnpushedCommits: $0.mayHaveUnpushedCommits)
                  })
    }
}

extension AdviceProject {
    fileprivate init(_ project: GitProject) {
        self.init(name: project.name, isOnGitHub: project.isOnGitHub, lastActivity: project.lastActivity,
                  mayHaveUnpushedCommits: project.mayHaveUnpushedCommits)
    }
}

extension AdvisorItem {
    fileprivate init(_ subject: AdviceSubject) {
        self.init(path: subject.url.path(percentEncoded: false), kind: subject.isFolder ? .folder : .file, sizeBytes: subject.sizeBytes,
                  modified: subject.modified, created: subject.created, categoryName: subject.categoryName)
    }
}

extension AdviceVerdict {
    fileprivate init(_ verdict: Verdict) {
        let source: Source = switch verdict.source {
        case .builtInRule(let id): .builtInRule(id: id, title: id)
        case .aiProvider(let provider, let model, let date): .provider(name: provider.displayName, model: model, date: date)
        }
        self.init(risk: AdviceRisk(verdict.risk), reason: verdict.reason, source: source,
                  confidence: verdict.confidence.map(AdviceConfidence.init), what: verdict.what)
    }
}

// Exhaustive switches, so a case added to the module does not compile until
// the screens can show it.

extension AdviceRisk {
    init(_ risk: RemovalRisk) {
        self = switch risk {
        case .low: .low
        case .medium: .medium
        case .high: .high
        }
    }
}

extension AdviceKeyCheck {
    init(_ check: KeyCheck) {
        self = switch check {
        case .works: .works
        case .modelUnavailable: .modelUnavailable
        case .notAccepted: .notAccepted
        case .forbidden: .forbidden
        }
    }
}

extension AdviceConfidence {
    init(_ confidence: Confidence) {
        self = switch confidence {
        case .low: .low
        case .medium: .medium
        case .high: .high
        }
    }
}

extension AdviceRecovery {
    init(_ recovery: Recovery) {
        self = switch recovery {
        case .recreatedAutomatically: .recreatedAutomatically
        case .downloadable: .downloadable
        case .rebuildable: .rebuildable
        case .notRecoverable: .notRecoverable
        }
    }
}

extension ProviderID {
    init(_ id: AdviceProviderID) {
        self = switch id {
        case .anthropic: .anthropic
        case .openAI: .openAI
        }
    }
}

extension AdviceProviderID {
    fileprivate init(_ id: ProviderID) {
        self = switch id {
        case .anthropic: .anthropic
        case .openAI: .openAI
        }
    }
}

extension ExclusionReason {
    fileprivate var explanation: String {
        switch self {
        case .privateAppData: "Private data"
        case .unverifiablePath: "Its location could not be checked"
        case .accountNameInPath: "Its path contains your account name"
        }
    }
}

extension AdviceFailure {
    /// The module's messages hold no key, header or reply text; see `AdvisorError`.
    init(_ error: AdvisorError) {
        self = switch error {
        case .missingAPIKey(let provider): .missingKey(AdviceProviderID(provider))
        case .keyStoreFailed(let failure): AdviceFailure(failure)
        // The module reports a wrong key and a key without permission alike.
        case .rejectedKey: .refusedKey("\(error) Check the key in Settings, and what the provider allows it to do.")
        case .http(_, status: 404, errorType: _): .failed("\(error) Check the model name in Settings.")
        case .malformedAnswer: .failed("The answer could not be read, so none of it was used. Try again.")
        // Both can also happen after the request has left the Mac.
        case .offline: .failed("The connection failed. Check that the Mac is online.")
        case .transportFailed: .failed("The request did not complete.")
        case .rateLimited: .rateLimited(error.description)
        case .emptyRequest, .invalidModel, .providerUnavailable, .http, .timedOut, .cancelled, .refused, .truncated:
            .failed(error.description)
        }
    }

    fileprivate init(_ error: PrepareError) {
        self = switch error {
        case .tooManyRows(let limit): .tooManyItems(limit: limit)
        case .promptTooLong(let limit): .failed("The prompt is too long. Use at most \(limit.formatted()) characters.")
        case .cannotSerialize: .failed("The request could not be prepared. Nothing was sent.")
        }
    }

    init(_ error: KeyStoreError) {
        self = switch error {
        case .unavailable(let status): .failed("The Keychain could not be used (status \(status)).")
        case .unreadableItem: .failed("The saved key could not be read. Paste it again.")
        }
    }
}
