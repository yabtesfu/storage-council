import Foundation

// The advisor screens' own types. They mirror the advisor module's public
// types, and `AdvisorAdapter` connects the two, so the screens and their
// tests do not depend on the module.

/// The cost of removing an item, as the screens show it. There is
/// deliberately no case for "safe to delete".
public enum AdviceRisk: Int, Comparable, CaseIterable, Sendable {
    /// Recreated automatically at little cost.
    case low
    /// An app must rebuild or download it again, or a setting or session is lost.
    case medium
    /// Data that may exist nowhere else, or an app or the system breaks.
    case high

    public static func < (lhs: AdviceRisk, rhs: AdviceRisk) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public enum AdviceConfidence: String, Sendable {
    case low
    case medium
    case high
}

/// What it takes to get an item back. It says nothing about whether removing
/// it is a good idea.
public enum AdviceRecovery: Sendable {
    case recreatedAutomatically
    case downloadable
    case rebuildable
    case notRecoverable
}

public enum AdviceProviderID: String, CaseIterable, Identifiable, Sendable {
    case anthropic
    case openAI

    public var id: Self { self }
}

public struct AdviceProvider: Identifiable, Equatable, Sendable {
    public let id: AdviceProviderID
    public let name: String
    public let defaultModel: String

    public init(id: AdviceProviderID, name: String, defaultModel: String) {
        self.id = id
        self.name = name
        self.defaultModel = defaultModel
    }
}

public struct AdviceVerdict: Equatable, Sendable {
    public enum Source: Equatable, Sendable {
        case builtInRule(id: String, title: String)
        case provider(name: String, model: String, date: Date)
    }

    public var risk: AdviceRisk
    /// For a provider's answer, the provider's own words.
    public var reason: String
    public var source: Source
    /// Present for a provider's answer only.
    public var confidence: AdviceConfidence?
    /// What the item is, in the provider's own words.
    public var what: String?

    public init(risk: AdviceRisk, reason: String, source: Source, confidence: AdviceConfidence? = nil, what: String? = nil) {
        self.risk = risk
        self.reason = reason
        self.source = source
        self.confidence = confidence
        self.what = what
    }
}

/// The Git project an item belongs to, as the Mac's own files describe it.
public struct AdviceProject: Equatable, Sendable {
    public var name: String
    /// `nil` when it could not be told.
    public var isOnGitHub: Bool?
    public var lastActivity: Date?
    /// `nil` when Git's records could not be read.
    public var mayHaveUnpushedCommits: Bool?

    public init(name: String, isOnGitHub: Bool?, lastActivity: Date? = nil, mayHaveUnpushedCommits: Bool? = nil) {
        self.name = name
        self.isOnGitHub = isOnGitHub
        self.lastActivity = lastActivity
        self.mayHaveUnpushedCommits = mayHaveUnpushedCommits
    }
}

/// What the built-in rules say about one item.
public struct BuiltInAdvice: Equatable, Sendable {
    public var verdict: AdviceVerdict
    public var recovery: AdviceRecovery
    public var owner: String?
    /// Set when the owning app is running and may be using the item. The
    /// risk is not changed by it.
    public var runningNote: String?
    public var project: AdviceProject?

    public init(verdict: AdviceVerdict, recovery: AdviceRecovery, owner: String? = nil, runningNote: String? = nil, project: AdviceProject? = nil) {
        self.verdict = verdict
        self.recovery = recovery
        self.owner = owner
        self.runningNote = runningNote
        self.project = project
    }
}

/// Everything known about one item: a built-in rule's verdict, a provider's
/// answer, or both.
public struct ItemAdvice: Equatable, Sendable {
    public var builtIn: BuiltInAdvice?
    public var answer: AdviceVerdict?
    /// The item as it was when the provider was asked.
    public var answeredSubject: AdviceSubject?
    /// Set when a later scan found the item changed. An outdated answer is
    /// still shown as history; its risk counts only when it is higher than
    /// the current verdict (see `showsOutdatedAnswer`).
    public var answerOutdated = false

    public init(builtIn: BuiltInAdvice? = nil, answer: AdviceVerdict? = nil) {
        self.builtIn = builtIn
        self.answer = answer
    }

    /// The provider's answer, if it still describes the item.
    public var currentAnswer: AdviceVerdict? {
        answerOutdated ? nil : answer
    }

    /// Whether an outdated answer decides the shown risk. It may raise the
    /// risk, never lower it, so a changed item never looks less risky
    /// because of an answer about what was there before. Without a rule, an
    /// outdated low impact answer is not shown either, since it would claim
    /// the changed item is cheap to recreate.
    public var showsOutdatedAnswer: Bool {
        guard answerOutdated, let answer else { return false }
        if let rule = builtIn?.verdict { return answer.risk > rule.risk }
        return answer.risk > .low
    }

    /// The verdict with the higher risk. With equal risks the built-in rule
    /// is shown, since it does not depend on a provider.
    public var shown: AdviceVerdict? {
        if showsOutdatedAnswer { return answer }
        guard let answer = currentAnswer else { return builtIn?.verdict }
        guard let rule = builtIn?.verdict else { return answer }
        return answer.risk > rule.risk ? answer : rule
    }

    /// What the item is, in a few words: the provider's, or the rule's name
    /// with the project it found.
    public var what: String? {
        if let what = currentAnswer?.what { return what }
        guard let builtIn, case .builtInRule(_, let title) = builtIn.verdict.source else { return nil }
        return builtIn.project.map { "\(title), \($0.name)" } ?? title
    }

    public var sourcesDisagree: Bool {
        guard let rule = builtIn?.verdict, let answer = currentAnswer else { return false }
        return rule.risk != answer.risk
    }
}

/// An item to judge, as the screens hand it to the engine.
public struct AdviceSubject: Hashable, Sendable {
    public var url: URL
    public var isFolder: Bool
    public var sizeBytes: Int64
    public var modified: Date?
    public var created: Date?
    /// Used by local rules only, never sent.
    public var categoryName: String

    public init(url: URL, isFolder: Bool, sizeBytes: Int64, modified: Date? = nil, created: Date? = nil, categoryName: String) {
        self.url = url
        self.isFolder = isFolder
        self.sizeBytes = sizeBytes
        self.modified = modified
        self.created = created
        self.categoryName = categoryName
    }

    /// Whether an answer about `self` still applies to `other`, found at the
    /// same path by a later scan. Any change in kind or size counts, because
    /// a different item at the same path must not inherit an old verdict.
    func describesSameItem(as other: AdviceSubject) -> Bool {
        url == other.url && isFolder == other.isFolder && sizeBytes == other.sizeBytes
            && (modified == nil || other.modified == nil || modified == other.modified)
    }
}

/// A request exactly as it would be sent, fixed before the user is asked.
public struct AdviceRequestPreview: Identifiable, Sendable {
    public struct Row: Identifiable, Equatable, Sendable {
        public let id: Int
        public let name: String
        /// The path as sent, with the home folder written as `~`.
        public let path: String
        public let isFolder: Bool
        public let sizeBytes: Int64
        public let modified: Date?
        public let created: Date?
        public let project: AdviceProject?

        public init(id: Int, name: String, path: String, isFolder: Bool, sizeBytes: Int64, modified: Date?, created: Date?, project: AdviceProject? = nil) {
            self.id = id
            self.name = name
            self.path = path
            self.isFolder = isFolder
            self.sizeBytes = sizeBytes
            self.modified = modified
            self.created = created
            self.project = project
        }
    }

    /// One of the messages the request is sent in.
    public struct Part: Equatable, Sendable {
        /// The rows in the form that is transmitted.
        public let serializedRows: String
        /// The items behind the rows, in the same order.
        public let items: [URL]

        public init(serializedRows: String, items: [URL]) {
            self.serializedRows = serializedRows
            self.items = items
        }
    }

    /// An item left out of the request. It stays on the Mac.
    public struct Excluded: Identifiable, Equatable, Sendable {
        public let url: URL
        public let reason: String

        public var id: URL { url }

        public init(url: URL, reason: String) {
            self.url = url
            self.reason = reason
        }
    }

    public let id = UUID()
    public let provider: AdviceProvider
    public let model: String
    /// Sent with every part.
    public private(set) var instruction: String
    /// The rows of all parts, numbered from 0 throughout.
    public let rows: [Row]
    public let parts: [Part]
    public let excluded: [Excluded]
    /// Whether this covers the whole scan and runs without the sheet.
    public let isAnalysis: Bool
    /// The engine's own request, which `AdviceEngine.send` transmits
    /// unchanged. The screens never read it.
    public private(set) var request: any Sendable

    public init(
        provider: AdviceProvider,
        model: String,
        instruction: String,
        rows: [Row],
        parts: [Part],
        excluded: [Excluded],
        isAnalysis: Bool = false,
        request: any Sendable
    ) {
        self.provider = provider
        self.model = model
        self.instruction = instruction
        self.rows = rows
        self.parts = parts
        self.excluded = excluded
        self.isAnalysis = isAnalysis
        self.request = request
    }

    /// The same rows with another instruction. It keeps its identity, so the
    /// sheet that shows it stays open while the user types a prompt.
    func replacing(instruction: String, request: any Sendable) -> AdviceRequestPreview {
        var copy = self
        copy.instruction = instruction
        copy.request = request
        return copy
    }

    public var isEmpty: Bool { rows.isEmpty }
    /// The items behind `rows`, in the same order.
    public var sentItems: [URL] { parts.flatMap(\.items) }
    /// The rows of every part, one part per paragraph.
    public var serializedRows: String { parts.map(\.serializedRows).joined(separator: "\n\n") }
}

/// A failure the screens can show. Messages never contain an API key.
public enum AdviceFailure: Error, Equatable, Sendable {
    case missingKey(AdviceProviderID)
    case tooManyItems(limit: Int)
    case invalidKey
    /// The provider did not accept the saved key for a request.
    case refusedKey(String)
    /// Too many requests for now; the same request may succeed a little later.
    case rateLimited(String)
    case failed(String)

    public var message: String {
        switch self {
        case .missingKey: "No API key is saved for this provider. Add one in Settings."
        case .tooManyItems(let limit): "One request can ask about at most \(limit) items. Select fewer items."
        case .invalidKey: "That does not look like an API key. Paste the whole key, without spaces."
        case .refusedKey(let message), .rateLimited(let message), .failed(let message): message
        }
    }
}

/// What a provider said about a saved key and one model.
public enum AdviceKeyCheck: Equatable, Sendable {
    case works
    /// The key is good, but not for this model.
    case modelUnavailable
    case notAccepted
    /// The provider refused the check although it did not call the key wrong.
    case forbidden
}

/// Built-in rules, request preparation and sending, behind one interface.
public protocol AdviceEngine: Sendable {
    var providers: [AdviceProvider] { get }
    /// Local rules only, without network.
    func builtInAdvice(for subject: AdviceSubject) -> BuiltInAdvice?
    /// The prompt used until the user writes another.
    var suggestedPrompt: String { get }
    /// Builds the complete request, leaving private items out. Sends nothing.
    /// Without a prompt the suggested one is used.
    func prepare(_ subjects: [AdviceSubject], provider: AdviceProviderID, model: String, prompt: String?) throws(AdviceFailure) -> AdviceRequestPreview
    /// Like `prepare`, for any number of items, split into parts.
    func prepareAnalysis(_ subjects: [AdviceSubject], provider: AdviceProviderID, model: String, prompt: String?) async throws(AdviceFailure) -> AdviceRequestPreview
    /// The same request with another prompt. Reads no files and sends nothing.
    func replacingPrompt(of preview: AdviceRequestPreview, with prompt: String?) throws(AdviceFailure) -> AdviceRequestPreview
    /// Transmits one part of the prepared request and nothing else. One
    /// verdict per item of the part, keyed by the item's URL.
    func send(_ preview: AdviceRequestPreview, part: Int) async throws(AdviceFailure) -> [URL: AdviceVerdict]
    /// Asks the provider whether the saved key works with the model. Sends
    /// the key and the model's ID, and nothing about any item.
    func checkKey(for provider: AdviceProviderID, model: String) async throws(AdviceFailure) -> AdviceKeyCheck
}

/// Where API keys live. Production uses the Keychain; tests use a fake.
public protocol AdviceKeyStore: Sendable {
    func hasKey(for provider: AdviceProviderID) throws(AdviceFailure) -> Bool
    /// Stores the pasted text as the key, or throws `invalidKey`. The text
    /// is not kept anywhere else.
    func saveKey(_ text: String, for provider: AdviceProviderID) throws(AdviceFailure)
    func deleteKey(for provider: AdviceProviderID) throws(AdviceFailure)
}

/// The provider and model choices, kept between launches.
public struct AdvicePreferences: Equatable, Sendable {
    public var provider: AdviceProviderID = .anthropic
    /// Models the user chose or typed, by provider. A missing entry means the default.
    public var models: [AdviceProviderID: String] = [:]
    /// The user's own prompt. `nil` means the suggested one.
    public var prompt: String?

    public init() {}
}

public protocol AdvicePreferencesStore: Sendable {
    func load() -> AdvicePreferences
    func save(_ preferences: AdvicePreferences)
}

/// Keeps preferences in the app's user defaults.
public struct UserDefaultsAdvicePreferences: AdvicePreferencesStore {
    private static let providerKey = "advisor.provider"
    private static let promptKey = "advisor.prompt"
    private static func modelKey(_ provider: AdviceProviderID) -> String { "advisor.model.\(provider.rawValue)" }

    public init() {}

    public func load() -> AdvicePreferences {
        let defaults = UserDefaults.standard
        var preferences = AdvicePreferences()
        if let raw = defaults.string(forKey: Self.providerKey), let provider = AdviceProviderID(rawValue: raw) {
            preferences.provider = provider
        }
        preferences.prompt = defaults.string(forKey: Self.promptKey)
        for provider in AdviceProviderID.allCases {
            if let model = defaults.string(forKey: Self.modelKey(provider)) {
                preferences.models[provider] = model
            }
        }
        return preferences
    }

    public func save(_ preferences: AdvicePreferences) {
        let defaults = UserDefaults.standard
        defaults.set(preferences.provider.rawValue, forKey: Self.providerKey)
        defaults.set(preferences.prompt, forKey: Self.promptKey)
        for provider in AdviceProviderID.allCases {
            defaults.set(preferences.models[provider], forKey: Self.modelKey(provider))
        }
    }
}
