import Foundation
import Observation
import StorageCouncilCleanup

/// A selected table row offered for cleanup, named as the table showed it.
struct CleanupCandidate: Identifiable, Equatable, Sendable {
    /// The scan's URL for the item. The engine may spell the same item
    /// differently, for example without `/System/Volumes/Data`.
    let url: URL
    let name: String
    let location: String

    var id: URL { url }
}

/// Whether `item` is `folder` or lies inside it, by path components, so a
/// folder `a` never contains a sibling `ab`. Both must be spelled the same
/// way, as the scan's URLs are. This groups and hides rows; it is not a
/// safety check, which the engine makes before each move.
func components(_ item: [String], areWithin folder: [String], strictly: Bool) -> Bool {
    (strictly ? item.count > folder.count : item.count >= folder.count) && item.starts(with: folder)
}

extension URL {
    var standardComponents: [String] { standardizedFileURL.pathComponents }
}

/// The checked plan shown for confirmation.
public struct CleanupProposal: Identifiable {
    struct Entry: Identifiable {
        let candidate: CleanupCandidate
        let item: CleanupItem
        /// The item's position in `plan.items`.
        let planIndex: Int
        var id: URL { candidate.url }
    }

    struct Refusal: Identifiable {
        let candidate: CleanupCandidate
        /// `nil` when the plan could not be matched to the selection.
        let reason: CleanupRefusal?
        var id: URL { candidate.url }

        var explanation: String {
            reason?.explanation
                ?? "Storage Council could not match this item to its check, so it is not offered."
        }
    }

    public let id = UUID()
    let plan: CleanupPlan
    /// Items offered with a checkbox.
    let entries: [Entry]
    /// Selected items inside an offered folder, refused or not. They are not
    /// offered on their own: they move with the folder, and moving them
    /// first would make it fail.
    let nested: [Nested]
    let refusals: [Refusal]

    struct Nested: Identifiable {
        let candidate: CleanupCandidate
        /// The offered folder holding it, by scan URL. It is the outermost
        /// one, which is itself never nested.
        let folder: URL
        var id: URL { candidate.url }

        func explanation(included: Set<URL>) -> String {
            included.contains(folder)
                ? "It is inside another selected folder and moves with it."
                : "Its folder is unchecked, so it stays in place."
        }
    }

    /// Pairs each planned item with the row it came from. The engine keeps
    /// the order of the URLs it is given, records a refusal under the URL it
    /// was given and keeps each item's last path component, so the items are
    /// the unrefused candidates in order. If that does not hold, nothing is
    /// offered.
    init(plan: CleanupPlan, candidates: [CleanupCandidate]) {
        self.plan = plan
        let reasons = Dictionary(plan.refused.map { ($0.url, $0.reason) }, uniquingKeysWith: { first, _ in first })
        let unrefused = candidates.filter { reasons[$0.url] == nil }
        guard unrefused.count == plan.items.count,
              zip(unrefused, plan.items).allSatisfy({ $0.url.lastPathComponent == $1.url.lastPathComponent })
        else {
            entries = []
            nested = []
            refusals = candidates.map { Refusal(candidate: $0, reason: nil) }
            return
        }
        let paired = zip(unrefused, plan.items).enumerated().map { index, pair in
            Entry(candidate: pair.0, item: pair.1, planIndex: index)
        }
        // Shortest first, so the first match is the outermost folder.
        let folders = paired.filter(\.item.isFolder)
            .map { (url: $0.candidate.url, components: $0.candidate.url.standardComponents) }
            .sorted { $0.components.count < $1.components.count }
        func container(_ candidate: CleanupCandidate) -> URL? {
            let item = candidate.url.standardComponents
            return folders.first { components(item, areWithin: $0.components, strictly: true) }?.url
        }
        entries = paired.filter { container($0.candidate) == nil }
        nested = candidates.compactMap { candidate in
            container(candidate).map { Nested(candidate: candidate, folder: $0) }
        }
        refusals = candidates.compactMap { candidate in
            guard container(candidate) == nil else { return nil }
            return reasons[candidate.url].map { Refusal(candidate: candidate, reason: $0) }
        }
    }

    var refusesIneligibleItems: Bool {
        refusals.contains { $0.reason == .notEligible }
    }

    /// The plan reduced to the chosen entries, chosen by position so that two
    /// items with one spelling could not stand in for each other. Relies on
    /// `CleanupPlan.keeping` testing each item once, in order, which
    /// `confirm()` checks by count.
    func keeping(_ chosen: [Entry]) -> CleanupPlan {
        let positions = Set(chosen.map(\.planIndex))
        var index = -1
        return plan.keeping { _ in
            index += 1
            return positions.contains(index)
        }
    }
}

/// What a confirmed cleanup did.
public struct CleanupSummary {
    struct Failure: Identifiable {
        let candidate: CleanupCandidate
        let explanation: String
        var id: URL { candidate.url }
    }

    /// Allocated bytes of the moved items, counting shared hard links once.
    let movedBytes: Int64
    let moved: [CleanupCandidate]
    /// Where the moved items are now, for those the system reported.
    let destinations: [URL]
    let failures: [Failure]

    /// `entries` are the confirmed entries in plan order. Each outcome is
    /// matched to the entry holding the same record.
    init(report: CleanupReport, entries: [CleanupProposal.Entry]) {
        movedBytes = report.movedBytes
        var moved: [CleanupCandidate] = []
        var destinations: [URL] = []
        var failures: [Failure] = []
        for (index, outcome) in report.outcomes.enumerated() {
            let entry = entries.indices.contains(index) && entries[index].item == outcome.item
                ? entries[index]
                : entries.first { $0.item == outcome.item }
            let candidate = entry?.candidate ?? CleanupCandidate(
                url: outcome.item.url, name: outcome.item.url.lastPathComponent,
                location: outcome.item.url.deletingLastPathComponent().path)
            switch outcome.result {
            case .moved(let destination):
                moved.append(candidate)
                if let destination { destinations.append(destination) }
            case .failed(let failure):
                failures.append(Failure(candidate: candidate, explanation: failure.explanation))
            }
        }
        self.moved = moved
        self.destinations = destinations
        self.failures = failures
    }
}

/// Keeps the folders whose contents the user allows to be moved to the Trash.
public protocol CleanupFolderStore: Sendable {
    func load() -> [URL]
    func save(_ folders: [URL])
}

/// Keeps the folders in the app's user defaults, by path.
public struct UserDefaultsCleanupFolders: CleanupFolderStore {
    private static let key = "cleanup.allowedFolders"

    public init() {}

    public func load() -> [URL] {
        (UserDefaults.standard.stringArray(forKey: Self.key) ?? [])
            .map { URL(filePath: $0, directoryHint: .isDirectory) }
    }

    public func save(_ folders: [URL]) {
        UserDefaults.standard.set(folders.map(\.path), forKey: Self.key)
    }
}

/// Moves the items the user selected and confirmed to the Trash.
///
/// Nothing moves without `confirm()`, which takes only the checked items of
/// the plan the user saw. The engine checks each item again immediately
/// before moving it, against the folders allowed at that moment.
@MainActor
@Observable
public final class CleanupModel {
    public enum Stage {
        case checking
        case confirming(CleanupProposal)
        case moving
        case finished(CleanupSummary)
    }

    /// `nil` when no cleanup is in progress.
    public private(set) var stage: Stage?
    /// Rows checked in the confirmation sheet, by scan URL. All offered rows
    /// start checked, because the user already selected them in the table.
    var included: Set<URL> = []
    public private(set) var folders: [URL]
    /// Receives the scan URLs of the items that moved.
    var onMoved: ([URL]) -> Void = { _ in }

    private let store: any CleanupFolderStore
    private let mover: any TrashMover
    private let basePolicy: CleanupPolicy
    private let home: URL
    /// Plans off the main actor. Tests replace it to hold a check open.
    var planner: @Sendable (CleanupEngine, [URL]) async -> CleanupPlan = { await CleanupModel.plan($0, $1) }
    /// Lets a check that finishes after the user cancelled, or after a newer
    /// check started, be discarded. A cancelled check still reads to the end
    /// off the main actor: the engine's plan cannot be stopped part way.
    private var checks = 0
    private(set) var checkTask: Task<Void, Never>?
    private(set) var moveTask: Task<Void, Never>?

    /// `basePolicy` supplies the protected locations; its allowed folders are
    /// replaced by the stored folders.
    public init(
        store: any CleanupFolderStore,
        mover: any TrashMover,
        basePolicy: CleanupPolicy,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self.store = store
        self.mover = mover
        self.basePolicy = basePolicy
        self.home = home
        folders = store.load()
    }

    /// The shipping configuration: the real Trash and the production policy.
    public static func production() -> CleanupModel {
        CleanupModel(store: UserDefaultsCleanupFolders(), mover: FileManagerTrashMover(), basePolicy: .production())
    }

    var policy: CleanupPolicy {
        var policy = basePolicy
        policy.allowedFolders = folders
        return policy
    }

    var isBusy: Bool {
        switch stage {
        case .checking, .moving: true
        default: false
        }
    }

    // MARK: Folders

    /// Adds folders by their resolved path. A symbolic link would otherwise
    /// match nothing, since the policy compares the folder itself.
    func addFolders(_ urls: [URL]) {
        for url in urls {
            let folder = url.resolvingSymlinksInPath().standardizedFileURL
            if !folders.contains(where: { $0.path == folder.path }) {
                folders.append(folder)
            }
        }
        store.save(folders)
    }

    /// Whether a folder reaches app data and settings: `/`, `/Users`,
    /// `/Volumes`, the home folder, its Library folder or the top folder of
    /// a disk. The user is
    /// warned before adding one; the app does not refuse it.
    func isBroad(_ url: URL) -> Bool {
        func usualSpelling(_ url: URL) -> String {
            let path = url.resolvingSymlinksInPath().standardizedFileURL.path
            let data = "/System/Volumes/Data"
            if path == data { return "/" }
            return path.hasPrefix(data + "/") ? String(path.dropFirst(data.count)) : path
        }
        let path = usualSpelling(url)
        let homePath = usualSpelling(home)
        if ["/", "/Users", "/Volumes", homePath, homePath + "/Library"].contains(path) { return true }
        return (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isVolumeKey]).isVolume) == true
    }

    func removeFolder(_ url: URL) {
        folders.removeAll { $0.path == url.path }
        store.save(folders)
    }

    // MARK: Cleanup

    func begin(_ candidates: [CleanupCandidate]) {
        guard let check = startChecking(candidates) else { return }
        checkTask = Task { await finishChecking(check, candidates) }
    }

    /// Plans the candidates off the main actor and shows the result.
    func check(_ candidates: [CleanupCandidate]) async {
        guard let check = startChecking(candidates) else { return }
        await finishChecking(check, candidates)
    }

    /// Runs in the caller's turn, so a second request in the same turn finds
    /// a check already under way.
    private func startChecking(_ candidates: [CleanupCandidate]) -> Int? {
        guard stage == nil, !candidates.isEmpty else { return nil }
        checks += 1
        stage = .checking
        return checks
    }

    private func finishChecking(_ check: Int, _ candidates: [CleanupCandidate]) async {
        let plan = await planner(CleanupEngine(policy: policy, mover: mover), candidates.map(\.url))
        guard check == checks, case .checking? = stage else { return }
        let proposal = CleanupProposal(plan: plan, candidates: candidates)
        included = Set(proposal.entries.map(\.id))
        stage = .confirming(proposal)
    }

    func confirmMove() {
        moveTask = Task { await confirm() }
    }

    /// Moves the checked items of the proposal on screen.
    func confirm() async {
        guard case .confirming(let proposal)? = stage else { return }
        let chosen = proposal.entries.filter { included.contains($0.id) }
        guard !chosen.isEmpty else { return }
        let kept = proposal.keeping(chosen)
        guard kept.items.count == chosen.count else {
            assertionFailure("The kept plan does not match the checked items")
            return
        }
        stage = .moving
        let report = await Self.perform(CleanupEngine(policy: policy, mover: mover), kept)
        let summary = CleanupSummary(report: report, entries: chosen.sorted { $0.planIndex < $1.planIndex })
        if !summary.moved.isEmpty { onMoved(summary.moved.map(\.url)) }
        stage = .finished(summary)
    }

    /// Closes the sheet. Ignored while items are moving, which cannot be stopped
    /// part way.
    func dismiss() {
        if case .moving? = stage { return }
        checks += 1
        stage = nil
        included = []
    }

    @concurrent
    nonisolated static func plan(_ engine: CleanupEngine, _ urls: [URL]) async -> CleanupPlan {
        engine.plan(urls)
    }

    @concurrent
    private nonisolated static func perform(_ engine: CleanupEngine, _ plan: CleanupPlan) async -> CleanupReport {
        engine.perform(plan)
    }
}

extension CleanupRefusal {
    var explanation: String {
        switch self {
        case .invalidPath: "Its path could not be read."
        case .missing: "It is no longer there."
        case .unreadable: "Storage Council could not read it."
        case .symbolicLink: "It is a symbolic link. Storage Council moves only files and folders."
        case .unsupportedType: "It is neither a file nor a folder."
        case .protectedLocation: "It is in a protected location, such as a system folder, iCloud Drive or the Trash."
        case .containsProtectedLocation: "It contains a protected location, such as a system folder, iCloud Drive or the Trash."
        case .volumeRoot: "It is a whole disk or volume."
        case .tooShallow: "It is too close to the top of the disk."
        case .notEligible: "It is not inside a folder you added in Settings."
        case .containsVolume: "It contains another disk or volume."
        case .pathRedirected: "A folder in its path now leads somewhere else."
        case .changed: "It changed after it was checked."
        }
    }
}

extension CleanupFailure {
    var explanation: String {
        switch self {
        case .refused(let refusal): "\(refusal.explanation) It was left in place."
        case .trashUnavailable: "Its disk has no Trash. It was left in place."
        case .moveFailed(let message): "macOS could not move it: \(message)"
        }
    }
}
