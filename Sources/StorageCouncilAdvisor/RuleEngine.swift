import Foundation

/// What the built in rules say about one item.
public struct RuleAdvice: Equatable, Sendable {
    /// The rule that decided: the highest risk of those that matched.
    public let rule: AdvisorRule
    /// Other rules that matched too, in id order.
    public let alsoMatched: [String]
    public let verdict: Verdict
    /// The owner of a matching rule that is running now, so that it may be using
    /// the item. The decisive rule's owner is preferred.
    public let runningOwner: OwningApp?
    /// The Git project the item belongs to, if any.
    public let project: GitProject?

    public var owningAppRunning: Bool { runningOwner != nil }

    /// A line to show beside the verdict when an owning app is running. The
    /// risk is not changed by it; the user decides.
    public var runningNote: String? {
        runningOwner.map { "\($0.name) is running and may be using this." }
    }
}

/// Matches items against rules, locally and without any network.
///
/// A path is read the ways `PathResolution` describes, and every reading must
/// match a rule for it to apply. When several rules match, the one with the highest risk decides, so a
/// broad rule can never hide a specific warning about the item's own location.
/// Rules look at the item's path only, not at what a folder holds, so a folder
/// that contains a riskier location gets the verdict for the folder itself. Equal risks go to the rule
/// that names more of the path, then to the lower id.
///
/// An item in a Git project also matches a project rule, which replaces the
/// rule about the personal folder the project happens to be in, but no other.
public struct RuleEngine: Sendable {
    private let rules: [AdvisorRule]
    private let foldedHomes: [[String]]
    private let runningApps: any RunningAppChecker
    private let projects: any ProjectFinder

    public init(
        rules: [AdvisorRule] = BuiltInRules.all,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        runningApps: any RunningAppChecker = NoRunningApps(),
        projects: any ProjectFinder = NoProjects()
    ) {
        self.rules = rules
        self.foldedHomes = PathResolution.forms(of: home).filter { !$0.isEmpty }.map { $0.map(PathResolution.folded) }
        self.runningApps = runningApps
        self.projects = projects
    }

    public func advise(for item: AdvisorItem) -> RuleAdvice? {
        guard let raw = PathResolution.components(of: item.path) else { return nil }
        // A rule describes where an item lives. When the spelled path and the path
        // with links followed differ, a rule applies only if both readings match it,
        // because a link such as ~/.npm pointing at a documents folder would
        // otherwise give a low verdict to files that are somewhere else. If the real
        // location cannot be determined, no rule applies.
        let spelled = PathResolution.withoutDataVolume(PathResolution.lexical(raw))
        guard let physical = PathResolution.physical(raw).map(PathResolution.withoutDataVolume) else { return nil }
        let folded = (physical == spelled ? [spelled] : [spelled, physical]).map { $0.map(PathResolution.folded) }

        var matched = rules.filter { rule in folded.allSatisfy { matches(rule.pattern, folded: $0) } }
        let membership = projects.membership(ofPath: item.path)
        if let membership {
            matched.removeAll(where: \.yieldsToProject)
            matched.append(membership.isRebuildable ? BuiltInRules.projectRebuildable : BuiltInRules.projectFile)
        }
        guard let decisive = matched.min(by: Self.moreImportant) else { return nil }
        let ordered = [decisive] + matched.filter { $0.id != decisive.id }.sorted(by: Self.moreImportant)
        let runningOwner = ordered.compactMap(\.owner).first {
            $0.bundleIdentifier.map(runningApps.isRunning(bundleIdentifier:)) ?? false
        }
        return RuleAdvice(
            rule: decisive,
            alsoMatched: matched.map(\.id).filter { $0 != decisive.id }.sorted(),
            verdict: Verdict(risk: decisive.risk, reason: decisive.reason, source: .builtInRule(id: decisive.id)),
            runningOwner: runningOwner,
            project: membership?.project)
    }

    private func matches(_ pattern: PathPattern, folded path: [String]) -> Bool {
        switch pattern.root {
        case .absolute:
            return pattern.matches(folded: path)
        case .home:
            for home in foldedHomes where path.starts(with: home) {
                if pattern.matches(folded: Array(path.dropFirst(home.count))) { return true }
            }
            return false
        }
    }

    /// Orders rules so that the one to show comes first.
    private static func moreImportant(_ lhs: AdvisorRule, _ rhs: AdvisorRule) -> Bool {
        if lhs.risk != rhs.risk { return lhs.risk > rhs.risk }
        if lhs.pattern.specificity != rhs.pattern.specificity { return lhs.pattern.specificity > rhs.pattern.specificity }
        return lhs.id < rhs.id
    }
}

/// What to show when a built in rule and an AI answer both judged an item.
///
/// The higher risk is shown. When the two risks differ, `disagreement` holds
/// both verdicts so that both reasons can be shown with the note.
public struct Advice: Equatable, Sendable {
    public struct Disagreement: Equatable, Sendable {
        public let rule: Verdict
        public let ai: Verdict
    }

    public let shown: Verdict
    public let disagreement: Disagreement?

    public static func combine(rule: Verdict?, ai: Verdict?) -> Advice? {
        switch (rule, ai) {
        case (nil, nil):
            return nil
        case (let only?, nil), (nil, let only?):
            return Advice(shown: only, disagreement: nil)
        case (let rule?, let ai?):
            let disagreement = rule.risk == ai.risk ? nil : Disagreement(rule: rule, ai: ai)
            // On equal risk the local, named rule is shown.
            return Advice(shown: ai.risk > rule.risk ? ai : rule, disagreement: disagreement)
        }
    }
}
