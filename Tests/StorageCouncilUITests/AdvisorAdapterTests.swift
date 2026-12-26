import Foundation
import Synchronization
import Testing
import StorageCouncilAdvisor
@testable import StorageCouncilUI

/// Records every request and answers with a scripted result. It opens no connection.
private final class RecordingTransport: HTTPTransport {
    private let recorded = Mutex<[HTTPRequest]>([])
    private let results: [Result<HTTPResponse, TransportFailure>]

    /// One result per request; the last one repeats.
    init(_ results: [Result<HTTPResponse, TransportFailure>]) { self.results = results }

    var requests: [HTTPRequest] { recorded.withLock { $0 } }

    func send(_ request: HTTPRequest) async throws(TransportFailure) -> HTTPResponse {
        let count = recorded.withLock { $0.append(request); return $0.count }
        return try results[min(count, results.count) - 1].get()
    }
}

/// Keys held in memory, in place of the Keychain.
private final class MemoryKeyStore: APIKeyStore {
    private let keys: Mutex<[ProviderID: APIKey]>
    private let failure: KeyStoreError?

    init(_ keys: [ProviderID: APIKey] = [:], failure: KeyStoreError? = nil) {
        self.keys = Mutex(keys)
        self.failure = failure
    }

    var saved: Set<ProviderID> { keys.withLock { Set($0.keys) } }

    func key(for provider: ProviderID) throws(KeyStoreError) -> APIKey? {
        if let failure { throw failure }
        return keys.withLock { $0[provider] }
    }

    func save(_ key: APIKey, for provider: ProviderID) throws(KeyStoreError) {
        if let failure { throw failure }
        keys.withLock { $0[provider] = key }
    }

    func deleteKey(for provider: ProviderID) throws(KeyStoreError) {
        if let failure { throw failure }
        _ = keys.withLock { $0.removeValue(forKey: provider) }
    }
}

/// Holds the key read until the task is cancelled, as a Keychain prompt that
/// the user answers after pressing Stop.
private final class PromptingKeyStore: APIKeyStore {
    private let started = Mutex(false)
    var isAsking: Bool { started.withLock { $0 } }

    func key(for provider: ProviderID) throws(KeyStoreError) -> APIKey? {
        started.withLock { $0 = true }
        let deadline = ContinuousClock.now + .seconds(5)
        while !Task.isCancelled, ContinuousClock.now < deadline { usleep(1_000) }
        return APIKey(Harness.keyText)
    }

    func save(_ key: APIKey, for provider: ProviderID) throws(KeyStoreError) {}
    func deleteKey(for provider: ProviderID) throws(KeyStoreError) {}
}

private final class ScriptedRunningApps: RunningAppChecker {
    private let running = Mutex<Set<String>>([])
    func set(_ identifiers: Set<String>) { running.withLock { $0 = identifiers } }
    func isRunning(bundleIdentifier: String) -> Bool { running.withLock { $0.contains(bundleIdentifier) } }
}

private struct FixedDates: ItemDateSource {
    func dates(atPath path: String) -> ItemDates {
        ItemDates(modified: Date(timeIntervalSince1970: 1_790_000_000.75), created: Date(timeIntervalSince1970: 1_780_000_000))
    }
}

/// The adapter over the real module, with a home folder that does not exist
/// and fakes for the network, the keys and the running apps.
private struct Harness {
    static let keyText = "sk-SENTINEL-7d1b3e9a5c20"
    static let home = URL(filePath: "/private/tmp/adapter-tests-nohome/casey", directoryHint: .isDirectory)

    let transport: RecordingTransport
    let runningApps = ScriptedRunningApps()
    let adapter: AdvisorAdapter

    init(_ results: Result<HTTPResponse, TransportFailure>..., keys: (any APIKeyStore)? = nil) {
        transport = RecordingTransport(results.isEmpty ? [.failure(.other)] : results)
        let keys = keys ?? MemoryKeyStore([.anthropic: APIKey(Self.keyText)!, .openAI: APIKey(Self.keyText)!])
        adapter = AdvisorAdapter(
            rules: RuleEngine(home: Self.home, runningApps: runningApps),
            preparer: RequestPreparer(home: Self.home, usersFolder: Self.home.deletingLastPathComponent(),
                                      systemPrivateFolders: [], accountNames: ["casey"], dates: FixedDates()),
            transport: transport, keyStore: keys, now: { Date(timeIntervalSince1970: 1_800_000_000) })
    }

    /// A reply in the provider's envelope around `answer`.
    static func reply(_ answer: String, from provider: AdviceProviderID = .anthropic) throws -> Result<HTTPResponse, TransportFailure> {
        let envelope: [String: Any] = switch provider {
        case .anthropic: ["content": [["type": "text", "text": answer]], "stop_reason": "end_turn"]
        case .openAI: ["status": "completed", "output": [["type": "message", "content": [["type": "output_text", "text": answer]]]]]
        }
        return .success(HTTPResponse(status: 200, body: try JSONSerialization.data(withJSONObject: envelope)))
    }

    static func subject(_ path: String, isFolder: Bool = false, size: Int64 = 1_000) -> AdviceSubject {
        AdviceSubject(url: home.appending(path: path), isFolder: isFolder, sizeBytes: size, categoryName: "CATEGORY-SENTINEL")
    }
}

@Suite struct AdvisorAdapterTests {
    private let notes = Harness.subject("Documents/notes \u{202E}txt.exe", size: 4_096)
    private let mail = Harness.subject("Library/Mail/secret-mail.db")
    private let project = Harness.subject("Projects/site", isFolder: true, size: 9_000_000)

    private func body(_ request: HTTPRequest) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: request.body) as? [String: Any])
    }

    /// The text the sheet shows, compared with the bytes given to the network.
    @Test(arguments: AdviceProviderID.allCases)
    func theShownRequestIsTheTransmittedBody(_ provider: AdviceProviderID) async throws {
        let answer = """
            [{"id": 0, "risk": "high", "reason": "Own work.", "confidence": "high"},
             {"id": 1, "risk": "medium", "reason": "A project.", "confidence": "low"}]
            """
        let harness = Harness(try Harness.reply(answer, from: provider))
        let shown = try harness.adapter.prepare([notes, mail, project], provider: provider, model: "typed-model", prompt: nil)
        #expect(harness.transport.requests.isEmpty)

        _ = try await harness.adapter.send(shown, part: 0)

        #expect(harness.transport.requests.count == 1)
        let request = try #require(harness.transport.requests.first)
        let sent = try body(request)
        #expect(sent["model"] as? String == shown.model)
        #expect(shown.model == "typed-model")
        switch provider {
        case .anthropic:
            #expect(request.url.host() == "api.anthropic.com")
            #expect(sent["system"] as? String == shown.instruction)
            let messages = try #require(sent["messages"] as? [[String: String]])
            #expect(messages == [["role": "user", "content": shown.serializedRows]])
            // Anything else in the body must be a fixed setting.
            #expect(Set(sent.keys) == ["model", "system", "messages", "max_tokens", "output_config"])
            #expect(sent["output_config"] as? [String: String] == ["effort": "low"])
        case .openAI:
            #expect(request.url.host() == "api.openai.com")
            #expect(sent["instructions"] as? String == shown.instruction)
            #expect(sent["input"] as? String == shown.serializedRows)
            #expect(Set(sent.keys) == ["model", "instructions", "input", "max_output_tokens", "reasoning", "store"])
            #expect(sent["reasoning"] as? [String: String] == ["effort": "low"])
            #expect(sent["store"] as? Bool == false)
        }

        // The table's rows say the same as the text that is sent.
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let rows = try decoder.decode([RequestRow].self, from: Data(shown.serializedRows.utf8))
        #expect(rows.map(\.id) == shown.rows.map(\.id))
        #expect(rows.map(\.name) == shown.rows.map(\.name))
        #expect(rows.map(\.path) == shown.rows.map(\.path))
        #expect(rows.map { $0.kind == .folder } == shown.rows.map(\.isFolder))
        #expect(rows.map(\.sizeBytes) == shown.rows.map(\.sizeBytes))
        #expect(rows.map(\.modified) == shown.rows.map(\.modified))
        #expect(rows.map(\.created) == shown.rows.map(\.created))
        #expect(shown.rows.map(\.path) == ["~/Documents/notes <U+202E>txt.exe", "~/Projects/site"])
        #expect(shown.rows.map(\.isFolder) == [false, true])
        #expect(shown.rows[0].modified == Date(timeIntervalSince1970: 1_790_000_000))

        let text = String(decoding: request.body, as: UTF8.self)
        for withheld in ["casey", "secret-mail", "CATEGORY-SENTINEL", "SENTINEL"] {
            #expect(!text.contains(withheld), "The body contains \(withheld)")
        }
    }

    /// Each part of an analysis transmits the prompt and its own paragraph of the shown rows.
    @Test(arguments: AdviceProviderID.allCases)
    func anAnalysisTransmitsExactlyTheShownParts(_ provider: AdviceProviderID) async throws {
        let harness = Harness(try Harness.reply("[]", from: provider))
        let subjects = (0..<60).map { Harness.subject("Files/item\($0)") } + [mail]
        let opened = try await harness.adapter.prepareAnalysis(subjects, provider: provider, model: "m", prompt: nil)
        let shown = try harness.adapter.replacingPrompt(of: opened, with: "My own words.")
        #expect(harness.transport.requests.isEmpty)
        #expect(shown.id == opened.id && shown.isAnalysis && shown.parts.count == 2)
        #expect(shown.rows.map(\.id) == Array(0..<60) && shown.excluded.map(\.url) == [mail.url])
        #expect(shown.instruction.hasPrefix("My own words.\n\n"))

        // The empty answer is an error; only the transmitted bodies matter here.
        for part in 0..<2 { _ = try? await harness.adapter.send(shown, part: part) }

        #expect(harness.transport.requests.count == 2)
        for (request, part) in zip(harness.transport.requests, shown.parts) {
            let sent = try body(request)
            switch provider {
            case .anthropic:
                #expect(sent["system"] as? String == shown.instruction)
                #expect(sent["messages"] as? [[String: String]] == [["role": "user", "content": part.serializedRows]])
            case .openAI:
                #expect(sent["instructions"] as? String == shown.instruction)
                #expect(sent["input"] as? String == part.serializedRows)
            }
        }
        await #expect(throws: AdviceFailure.self) { try await harness.adapter.send(shown, part: 2) }
        // A prompt shown but not prepared is never sent.
        await #expect(throws: AdviceFailure.self) {
            try await harness.adapter.send(shown.replacing(instruction: "Other.", request: shown.request), part: 0)
        }
        #expect(harness.transport.requests.count == 2)
    }

    @Test func anAnalysisOfPrivateItemsShowsWhyNothingCanBeSent() async throws {
        let shown = try await Harness().adapter.prepareAnalysis([mail], provider: .anthropic, model: "m", prompt: nil)
        #expect(shown.isEmpty && shown.isAnalysis && shown.excluded.count == 1)
    }

    @Test func answersReachTheirOwnItemsWhenPrivateOnesAreLeftOut() async throws {
        // Rows are answered out of order.
        let harness = Harness(try Harness.reply("""
            [{"id": 1, "risk": "low", "reason": "Second.", "confidence": "medium"},
             {"id": 0, "risk": "high", "reason": "First.", "confidence": "low"}]
            """))
        let shown = try harness.adapter.prepare([mail, notes, project], provider: .anthropic, model: "m", prompt: nil)
        #expect(shown.sentItems == [notes.url, project.url])
        #expect(shown.excluded == [.init(url: mail.url, reason: "Private data")])

        let answers = try await harness.adapter.send(shown, part: 0)

        let source = AdviceVerdict.Source.provider(name: "Anthropic Claude", model: "m", date: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(answers == [
            notes.url: AdviceVerdict(risk: .high, reason: "First.", source: source, confidence: .low),
            project.url: AdviceVerdict(risk: .low, reason: "Second.", source: source, confidence: .medium),
        ])
    }

    @Test func aFolderAddressWithATrailingSlashKeepsItsAnswer() async throws {
        let harness = Harness(try Harness.reply(#"[{"id": 0, "risk": "low", "reason": "R.", "confidence": "low"}]"#))
        let folder = AdviceSubject(url: Harness.home.appending(path: "Projects/a b%20c", directoryHint: .isDirectory),
                                   isFolder: true, sizeBytes: 1, categoryName: "Other")

        let shown = try harness.adapter.prepare([folder], provider: .anthropic, model: "m", prompt: nil)
        let answers = try await harness.adapter.send(shown, part: 0)

        #expect(shown.rows.map(\.name) == ["a b%20c"])
        #expect(answers.keys.map(\.self) == [folder.url])
    }

    /// A scan of the Data volume reports its items under this prefix.
    @Test func itemsOfADataVolumeScanAreJudgedAndSentLikeAnyOther() async throws {
        let harness = Harness(try Harness.reply(#"[{"id": 0, "risk": "low", "reason": "R.", "confidence": "low"}]"#))
        func scanned(_ path: String) -> AdviceSubject {
            AdviceSubject(url: URL(filePath: "/System/Volumes/Data" + Harness.home.path + "/" + path), isFolder: false, sizeBytes: 1, categoryName: "Other")
        }
        let npm = scanned(".npm/_cacache")

        #expect(harness.adapter.builtInAdvice(for: npm)?.verdict.source == .builtInRule(id: "npm.cache", title: "npm package cache"))
        let shown = try harness.adapter.prepare([scanned("Library/Mail/x"), npm], provider: .anthropic, model: "m", prompt: nil)
        #expect(shown.rows.map(\.path) == ["~/.npm/_cacache"])
        #expect(shown.excluded.count == 1)
        #expect(try await harness.adapter.send(shown, part: 0).keys.map(\.self) == [npm.url])
    }

    /// Each field the sheet shows is changed in turn; none may be sent.
    @Test(arguments: ["provider", "model", "instruction", "rows", "text", "items", "order", "request"])
    func aPreviewThatDoesNotMatchItsRequestIsNotSent(_ field: String) async throws {
        let harness = Harness(try Harness.reply("[]"))
        let real = try harness.adapter.prepare([notes, project], provider: .anthropic, model: "m", prompt: nil)
        let changed = AdviceRequestPreview(
            provider: field == "provider" ? harness.adapter.providers[1] : real.provider,
            model: field == "model" ? "other" : real.model,
            instruction: field == "instruction" ? "Other." : real.instruction,
            rows: field == "rows" ? [] : real.rows,
            parts: [.init(serializedRows: field == "text" ? "[]" : real.serializedRows,
                          items: field == "items" ? [] : field == "order" ? real.sentItems.reversed() : real.sentItems)],
            excluded: real.excluded,
            request: field == "request" ? "not a request" : real.request)

        await #expect(throws: AdviceFailure.failed("The request shown is not the one that was prepared, so nothing was sent. Cancel and ask again.")) {
            try await harness.adapter.send(changed, part: 0)
        }
        #expect(harness.transport.requests.isEmpty)
    }

    @Test func reportsMoreItemsThanOneRequestCarries() {
        let harness = Harness()
        let subjects = (0...RequestPreparer.maximumRows).map { Harness.subject("Documents/\($0)") }

        #expect(throws: AdviceFailure.tooManyItems(limit: RequestPreparer.maximumRows)) {
            try harness.adapter.prepare(subjects, provider: .anthropic, model: "m", prompt: nil)
        }
    }

    @Test func aRequestWithOnlyPrivateItemsIsShownEmpty() throws {
        let shown = try Harness().adapter.prepare([mail], provider: .anthropic, model: "m", prompt: nil)

        #expect(shown.isEmpty)
        #expect(shown.excluded.map(\.url) == [mail.url])
    }

    @Test(arguments: [
        (Result<HTTPResponse, TransportFailure>.failure(.offline), "The connection failed. Check that the Mac is online."),
        (.failure(.timedOut), "The request timed out."),
        (.failure(.other), "The request did not complete."),
        (.success(HTTPResponse(status: 401, body: Data("{\"error\":{\"message\":\"\(Harness.keyText)\"}}".utf8))),
         "Anthropic Claude did not accept the API key. Check the key in Settings, and what the provider allows it to do."),
        (.success(HTTPResponse(status: 404, body: Data(#"{"error":{"type":"not_found_error"}}"#.utf8))),
         "Anthropic Claude refused the request (status 404, not_found_error). Check the model name in Settings."),
        (.success(HTTPResponse(status: 429, body: Data())), "Anthropic Claude is limiting requests. Try again later."),
        (.success(HTTPResponse(status: 200, body: Data("nonsense".utf8))),
         "The answer could not be read, so none of it was used. Try again."),
    ])
    func failuresAreShownWithoutTheKey(_ result: Result<HTTPResponse, TransportFailure>, _ message: String) async throws {
        let harness = Harness(result)
        let shown = try harness.adapter.prepare([notes], provider: .anthropic, model: "m", prompt: nil)

        let failure = await #expect(throws: AdviceFailure.self) { try await harness.adapter.send(shown, part: 0) }

        #expect(failure?.message == message)
        // Told apart, so that Settings stops saying the key works.
        #expect((failure == .refusedKey(message)) == message.contains("did not accept"))
        #expect(!String(reflecting: failure).contains("SENTINEL"))
    }

    @Test func aMissingOrUnreadableKeySendsNothing() async throws {
        let missing = Harness(keys: MemoryKeyStore())
        let shown = try missing.adapter.prepare([notes], provider: .openAI, model: "m", prompt: nil)
        await #expect(throws: AdviceFailure.missingKey(.openAI)) { try await missing.adapter.send(shown, part: 0) }

        let locked = Harness(keys: MemoryKeyStore(failure: .unavailable(status: -25308)))
        let other = try locked.adapter.prepare([notes], provider: .openAI, model: "m", prompt: nil)
        await #expect(throws: AdviceFailure.failed("The Keychain could not be used (status -25308).")) { try await locked.adapter.send(other, part: 0) }

        #expect(missing.transport.requests.isEmpty)
        #expect(locked.transport.requests.isEmpty)
    }

    @Test func showsTheBuiltInRuleWithItsOwnerAndRecovery() {
        let harness = Harness()
        let derived = Harness.subject("Library/Developer/Xcode/DerivedData/App", isFolder: true)
        harness.runningApps.set(["com.apple.dt.Xcode"])

        #expect(harness.adapter.builtInAdvice(for: derived) == BuiltInAdvice(
            verdict: AdviceVerdict(risk: .medium, reason: "Xcode rebuilds it, but a large project can take a long time to build again.",
                                   source: .builtInRule(id: "xcode.derived-data", title: "Xcode build products")),
            recovery: .rebuildable, owner: "Xcode", runningNote: "Xcode is running and may be using this."))
        #expect(harness.adapter.builtInAdvice(for: notes)?.verdict.risk == .high)
        #expect(harness.adapter.builtInAdvice(for: Harness.subject("somewhere/else.bin")) == nil)
        #expect(harness.transport.requests.isEmpty)
    }

    @Test func everyRiskConfidenceAndRecoveryKeepsItsMeaning() {
        #expect(RemovalRisk.allCases.map { String(describing: AdviceRisk($0)) } == RemovalRisk.allCases.map(\.rawValue))
        #expect(Confidence.allCases.map { AdviceConfidence($0).rawValue } == Confidence.allCases.map(\.rawValue))
        for recovery in [Recovery.recreatedAutomatically, .downloadable, .rebuildable, .notRecoverable] {
            #expect(String(describing: AdviceRecovery(recovery)) == recovery.rawValue)
        }
    }

    @Test func offersBothProvidersWithTheModulesDefaults() {
        #expect(Harness().adapter.providers == [
            AdviceProvider(id: .anthropic, name: "Anthropic Claude", defaultModel: ProviderID.anthropic.defaultModel),
            AdviceProvider(id: .openAI, name: "OpenAI", defaultModel: ProviderID.openAI.defaultModel),
        ])
    }

    @Test func theModelMenuKnowsTheModulesDefaults() {
        for provider in Harness().adapter.providers {
            let option = AdviceModelList.models(for: provider).all.first { $0.id == provider.defaultModel }
            #expect(option?.price != nil, "\(provider.defaultModel) is missing from the list")
        }
    }

    @Test(arguments: [(200, AdviceKeyCheck.works), (401, .notAccepted), (403, .forbidden), (404, .modelUnavailable)])
    func aKeyCheckSendsTheModelAndNoBody(_ status: Int, _ expected: AdviceKeyCheck) async throws {
        let harness = Harness(.success(HTTPResponse(status: status, body: Data(#"{"error":{"code":"invalid_api_key"}}"#.utf8))))

        #expect(try await harness.adapter.checkKey(for: .openAI, model: "gpt-6-luna") == expected)

        let request = try #require(harness.transport.requests.first)
        #expect(harness.transport.requests.count == 1)
        #expect(request.url.absoluteString == "https://api.openai.com/v1/models/gpt-6-luna")
        #expect(request.body.isEmpty)
    }

    @Test func aKeyCheckWithoutAKeyOrConnectionFails() async {
        await #expect(throws: AdviceFailure.missingKey(.anthropic)) {
            try await Harness(keys: MemoryKeyStore()).adapter.checkKey(for: .anthropic, model: "m")
        }
        await #expect(throws: AdviceFailure.failed("The connection failed. Check that the Mac is online.")) {
            try await Harness(.failure(.offline)).adapter.checkKey(for: .anthropic, model: "m")
        }
    }

    @Test func keysAreCheckedSavedAndRemovedPerProvider() throws {
        let store = MemoryKeyStore()
        let keys = AdvisorKeyStoreAdapter(store: store)

        #expect(throws: AdviceFailure.invalidKey) { try keys.saveKey("two words", for: .openAI) }
        #expect(store.saved.isEmpty)
        try keys.saveKey("  \(Harness.keyText)\n", for: .openAI)
        #expect(store.saved == [.openAI])
        #expect(try keys.hasKey(for: .openAI))
        #expect(try !keys.hasKey(for: .anthropic))
        try keys.deleteKey(for: .openAI)
        #expect(store.saved.isEmpty)

        let broken = AdvisorKeyStoreAdapter(store: MemoryKeyStore(failure: .unreadableItem))
        #expect(throws: AdviceFailure.failed("The saved key could not be read. Paste it again.")) { try broken.hasKey(for: .openAI) }
    }
}

/// The screens' model over the real module.
@MainActor
@Suite struct AdvisorWiringTests {
    private func model(_ harness: Harness) -> AdvisorModel {
        AdvisorModel(engine: harness.adapter, keyStore: AdvisorKeyStoreAdapter(store: MemoryKeyStore()),
                     preferencesStore: InMemoryPreferences(), highlightDuration: .milliseconds(20))
    }

    @Test func nothingIsSentUntilSendIsPressedAndTheAnswerJoinsTheRule() async throws {
        let harness = Harness(try Harness.reply(#"[{"id": 0, "risk": "high", "reason": "Unsure.", "confidence": "low"}]"#))
        let advisor = model(harness)
        let cache = Harness.subject(".npm", isFolder: true)
        advisor.checkBuiltIn([cache])
        #expect(advisor.advice[cache.url]?.shown?.risk == .low)

        advisor.prepareRequest(for: [cache])
        #expect(advisor.pendingRequest?.model == ProviderID.anthropic.defaultModel)
        #expect(harness.transport.requests.isEmpty)
        advisor.sendPending()
        try await waitUntil { advisor.pendingRequest == nil }

        #expect(harness.transport.requests.count == 1)
        #expect(advisor.advice[cache.url]?.shown?.risk == .high)
        #expect(advisor.advice[cache.url]?.sourcesDisagree == true)
    }

    @Test func lookingAtAnItemAgainUpdatesWhetherItsAppIsRunning() {
        let harness = Harness()
        let advisor = model(harness)
        var changes = 0
        advisor.onAdviceChange = { changes += 1 }
        let image = Harness.subject("Data/Docker.raw")
        harness.runningApps.set(["com.docker.docker"])
        advisor.checkBuiltIn([image])
        #expect(advisor.advice[image.url]?.builtIn?.runningNote == "Docker is running and may be using this.")

        harness.runningApps.set([])
        advisor.refreshBuiltIn([image])
        #expect(advisor.advice[image.url]?.builtIn?.runningNote == nil)
        #expect(changes == 1)

        advisor.refreshBuiltIn([image])
        #expect(changes == 1)
    }

    @Test func stopWhileTheKeychainAsksSendsNothing() async throws {
        let keys = PromptingKeyStore()
        let harness = Harness(try Harness.reply("[]"), keys: keys)
        let advisor = model(harness)
        advisor.prepareRequest(for: [Harness.subject("Documents/a")])
        advisor.sendPending()
        try await waitUntil { keys.isAsking }

        advisor.cancelRequest()
        try await Task.sleep(for: .milliseconds(100))

        #expect(harness.transport.requests.isEmpty)
        #expect(advisor.failures.isEmpty)
    }

    @Test func sendAgainRepeatsTheShownRequestEvenIfTheSettingsChanged() async throws {
        let harness = Harness(.failure(.timedOut), try Harness.reply(#"[{"id": 0, "risk": "medium", "reason": "R.", "confidence": "low"}]"#))
        let advisor = model(harness)
        let item = Harness.subject("Documents/a")
        advisor.prepareRequest(for: [item])
        let shown = try #require(advisor.pendingRequest)
        advisor.sendPending()
        try await waitUntil { advisor.sendState == .failed("The request timed out.") }
        advisor.preferences.provider = .openAI
        advisor.preferences.models[.anthropic] = "another-model"

        advisor.sendPending()
        try await waitUntil { advisor.pendingRequest == nil }

        let sent = harness.transport.requests
        #expect(sent.count == 2)
        #expect(sent.map(\.url) == [sent[0].url, sent[0].url])
        #expect(sent.map(\.body) == [sent[0].body, sent[0].body])
        #expect(String(decoding: sent[0].body, as: UTF8.self).contains(#""model":"\#(shown.model)""#))
        #expect(advisor.advice[item.url]?.answer?.risk == .medium)
    }
}
