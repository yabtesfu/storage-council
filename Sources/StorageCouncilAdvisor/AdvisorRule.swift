import Foundation

/// What it takes to get an item back after it is gone. It says nothing about
/// whether removing it is a good idea.
public enum Recovery: String, Sendable, Equatable {
    /// The owning app or tool recreates it when it needs it.
    case recreatedAutomatically
    /// It can be downloaded again, which takes time and may take bandwidth or a login.
    case downloadable
    /// It can be rebuilt from other files, which takes time.
    case rebuildable
    /// Nothing recreates it. It may exist nowhere else.
    case notRecoverable
}

public struct OwningApp: Sendable, Equatable {
    public let name: String
    /// Used to ask whether the app is running. `nil` for command line tools.
    public let bundleIdentifier: String?

    public init(name: String, bundleIdentifier: String? = nil) {
        self.name = name
        self.bundleIdentifier = bundleIdentifier
    }
}

/// A location, written as path components with two kinds of wildcard.
public struct PathPattern: Sendable, Equatable {
    public enum Root: Sendable, Equatable {
        /// Relative to the current user's home folder.
        case home
        /// From the root of the disk.
        case absolute
    }

    public enum Part: Sendable, Equatable {
        case literal(String)
        /// Any single component.
        case anyOne
        /// Any number of leading components, including none. Valid as the first part only.
        case anyDepth
    }

    public enum Scope: Sendable, Equatable {
        /// The location itself.
        case itself
        /// The location and everything inside it.
        case itselfAndInside
    }

    public let root: Root
    public let parts: [Part]
    public let scope: Scope

    public init(root: Root, parts: [Part], scope: Scope) {
        precondition(!parts.dropFirst().contains(.anyDepth), "anyDepth is valid as the first part only")
        self.root = root
        self.parts = parts
        self.scope = scope
    }

    /// Home relative, matching the location and everything inside it.
    public static func home(_ names: String..., scope: Scope = .itselfAndInside) -> PathPattern {
        PathPattern(root: .home, parts: names.map(Self.part), scope: scope)
    }

    public static func absolute(_ names: String..., scope: Scope = .itselfAndInside) -> PathPattern {
        PathPattern(root: .absolute, parts: names.map(Self.part), scope: scope)
    }

    /// Anywhere on the disk: the names, at any depth.
    public static func anywhere(_ names: String..., scope: Scope = .itselfAndInside) -> PathPattern {
        PathPattern(root: .absolute, parts: [.anyDepth] + names.map(Self.part), scope: scope)
    }

    private static func part(_ name: String) -> Part { name == "*" ? .anyOne : .literal(name) }

    /// How many components must be named. The tie breaker between rules of equal risk.
    var specificity: Int {
        parts.reduce(0) { total, part in
            if case .literal = part { total + 1 } else { total }
        }
    }

    /// Whether the folded components `path` (home prefix already removed for a
    /// home pattern) fall under this pattern.
    func matches(folded path: [String]) -> Bool {
        let anyDepth = parts.first == .anyDepth
        let fixed = anyDepth ? Array(parts.dropFirst()) : parts
        guard path.count >= fixed.count else { return false }
        let offsets = anyDepth ? Array(0...(path.count - fixed.count)) : [0]
        for offset in offsets {
            let window = path[offset..<(offset + fixed.count)]
            let fits = zip(window, fixed).allSatisfy { name, part in
                switch part {
                case .literal(let literal): name == PathResolution.folded(literal)
                case .anyOne: true
                case .anyDepth: false
                }
            }
            guard fits else { continue }
            if scope == .itselfAndInside || offset + fixed.count == path.count { return true }
        }
        return false
    }
}

/// One thing the advisor knows about, by location.
public struct AdvisorRule: Sendable, Equatable {
    public let id: String
    public let title: String
    public let risk: RemovalRisk
    public let reason: String
    public let recovery: Recovery
    public let owner: OwningApp?
    public let pattern: PathPattern
    /// Set for a rule about a whole folder of personal files. For an item in a
    /// Git project the project's rule replaces it, since it knows more.
    public let yieldsToProject: Bool

    public init(
        id: String, title: String, risk: RemovalRisk, reason: String, recovery: Recovery,
        owner: OwningApp? = nil, pattern: PathPattern, yieldsToProject: Bool = false
    ) {
        self.id = id
        self.title = title
        self.risk = risk
        self.reason = reason
        self.recovery = recovery
        self.owner = owner
        self.pattern = pattern
        self.yieldsToProject = yieldsToProject
    }
}
