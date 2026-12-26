import Foundation

/// The cost of removing an item. There is deliberately no case for "safe to delete".
/// The raw values are the only strings accepted from a provider's answer.
public enum RemovalRisk: String, Codable, Sendable, CaseIterable, Comparable {
    /// Data that may exist nowhere else, or an app or the system breaks.
    case high
    /// An app must rebuild or download it again, or a setting or session is lost.
    case medium
    /// Recreated automatically at little cost.
    case low

    private var severity: Int {
        switch self {
        case .low: 0
        case .medium: 1
        case .high: 2
        }
    }

    public static func < (lhs: RemovalRisk, rhs: RemovalRisk) -> Bool {
        lhs.severity < rhs.severity
    }
}

public enum Confidence: String, Codable, Sendable, CaseIterable {
    case low
    case medium
    case high
}

public enum VerdictSource: Equatable, Sendable {
    /// A named built in rule.
    case builtInRule(id: String)
    /// A provider's answer, with the model and the day it was given.
    case aiProvider(ProviderID, model: String, date: Date)
}

public struct Verdict: Equatable, Sendable {
    public var risk: RemovalRisk
    /// For an AI answer these are the provider's own words.
    public var reason: String
    public var source: VerdictSource
    /// Present for AI answers only.
    public var confidence: Confidence?
    /// What the item is, in the provider's own words, if it said so readably.
    public var what: String?

    public init(risk: RemovalRisk, reason: String, source: VerdictSource, confidence: Confidence? = nil, what: String? = nil) {
        self.risk = risk
        self.reason = reason
        self.source = source
        self.confidence = confidence
        self.what = what
    }
}
