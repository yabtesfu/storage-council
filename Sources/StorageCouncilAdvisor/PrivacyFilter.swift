import Foundation

public enum ExclusionReason: String, Equatable, Sendable {
    /// Inside private app data, or the folder itself. Judged by built in rules only.
    case privateAppData
    /// The path is relative, contains a NUL byte, loops through links or cannot
    /// be inspected. An item that cannot be placed is treated as private.
    case unverifiablePath
    /// The path that would be sent contains the account name, in a folder name or a file name.
    case accountNameInPath
}

public enum PathAssessment: Equatable, Sendable {
    /// The path as it may be sent: inside the home folder it starts with `~`.
    case sendable(path: String)
    case excluded(ExclusionReason)
}

/// Decides which paths may leave the Mac, and in what spelling.
///
/// Private app data is never sent. A path counts as private when any reading
/// of it matches a private location (see `PathResolution`), or when the device
/// and inode of the item or one of its parents is that of a private location.
/// The identity check is what catches spellings the name comparison does not
/// foresee. The filter takes a snapshot of those identities when it is created,
/// so make a new one for each request.
public struct PrivacyFilter: Sendable {
    /// Private folders inside the home folder. Everything inside them, and the
    /// folders themselves, are private.
    static let homeRelativeLocations: [[String]] = [
        ["Library", "Mail"],
        ["Library", "Messages"],
        ["Library", "Safari"],
        ["Library", "Calendars"],
        ["Library", "Application Support", "AddressBook"],
        ["Library", "Keychains"],
        ["Library", "Containers"],
        ["Library", "Group Containers"],
        ["Library", "Mobile Documents"],
        ["Library", "CloudStorage"],
    ]

    private struct Identity: Hashable, Sendable {
        let device: dev_t
        let inode: ino_t

        init?(atPath path: String) {
            var info = stat()
            guard stat(path, &info) == 0 else { return nil }
            device = info.st_dev
            inode = info.st_ino
        }
    }

    /// The home folder as given and with its links resolved, Data volume prefix removed.
    private let homeForms: [[String]]
    private let foldedHomeForms: [[String]]
    private let foldedUsersForms: [[String]]
    private let foldedPrivateLocations: [[String]]
    private let privateIdentities: Set<Identity>
    private let accountNameMatcher: AccountNameMatcher

    public init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        usersFolder: URL = URL(filePath: "/Users", directoryHint: .isDirectory),
        systemPrivateFolders: [URL] = [URL(filePath: "/Library/Keychains", directoryHint: .isDirectory)],
        accountNames: [String]? = nil
    ) {
        let homeForms = Self.forms(of: home).filter { !$0.isEmpty }
        let usersForms = Self.forms(of: usersFolder).filter { !$0.isEmpty }
        let locations = homeForms.flatMap { form in Self.homeRelativeLocations.map { form + $0 } }
            + systemPrivateFolders.flatMap(Self.forms(of:)).filter { !$0.isEmpty }

        var identities = Set(locations.compactMap { Identity(atPath: "/" + $0.joined(separator: "/")) })
        let foldedHomes = homeForms.map { $0.map(PathResolution.folded) }
        for users in usersForms {
            let folder = "/" + users.joined(separator: "/")
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
            for name in names where !foldedHomes.contains(users.map(PathResolution.folded) + [PathResolution.folded(name)]) {
                if let identity = Identity(atPath: folder + "/" + name) { identities.insert(identity) }
            }
        }

        self.homeForms = homeForms
        self.foldedHomeForms = foldedHomes
        self.foldedUsersForms = usersForms.map { $0.map(PathResolution.folded) }
        self.foldedPrivateLocations = locations.map { $0.map(PathResolution.folded) }
        self.privateIdentities = identities
        // The home folder's name and the login name can differ, and either reveals the account.
        let names = accountNames ?? (homeForms.compactMap(\.last) + [NSUserName()])
        self.accountNameMatcher = AccountNameMatcher(names: names)
    }

    /// The location as given and with its links resolved, both without the
    /// Data volume prefix and without repeats.
    private static func forms(of url: URL) -> [[String]] {
        guard let raw = PathResolution.components(of: url.path(percentEncoded: false)) else { return [] }
        let lexical = PathResolution.withoutDataVolume(PathResolution.lexical(raw))
        guard let physical = PathResolution.physical(raw).map(PathResolution.withoutDataVolume),
              physical != lexical
        else { return [lexical] }
        return [lexical, physical]
    }

    public func assess(path: String) -> PathAssessment {
        guard let raw = PathResolution.components(of: path), raw.first != ".vol" else {
            // `/.vol/<device>/<inode>` reaches a folder by identity, with no name to compare.
            return .excluded(.unverifiablePath)
        }
        let lexical = PathResolution.withoutDataVolume(PathResolution.lexical(raw))
        if isPrivate(lexical) { return .excluded(.privateAppData) }

        guard let resolved = PathResolution.physical(raw) else { return .excluded(.unverifiablePath) }
        let physical = PathResolution.withoutDataVolume(resolved)
        if isPrivate(physical) || hasPrivateIdentity(resolved) { return .excluded(.privateAppData) }

        guard let sendable = sendablePath(lexical: lexical, physical: physical) else {
            return .excluded(.accountNameInPath)
        }
        return .sendable(path: sendable)
    }

    private func isPrivate(_ components: [String]) -> Bool {
        let folded = components.map(PathResolution.folded)
        if foldedPrivateLocations.contains(where: { folded.starts(with: $0) }) { return true }
        if folded.contains(where: { $0.hasSuffix(".photoslibrary") }) { return true }
        // Every home folder under the users folder except the current user's.
        for users in foldedUsersForms where folded.count > users.count && folded.starts(with: users) {
            if !foldedHomeForms.contains(Array(folded.prefix(users.count + 1))) { return true }
        }
        return false
    }

    /// Whether the item or a parent of it is one of the private locations or
    /// another user's home folder. `resolved` has no links, so `stat` on each
    /// prefix is the identity of that very folder.
    private func hasPrivateIdentity(_ resolved: [String]) -> Bool {
        guard !privateIdentities.isEmpty else { return false }
        return resolved.indices.contains { index in
            let prefix = "/" + resolved[...index].joined(separator: "/")
            return Identity(atPath: prefix).map(privateIdentities.contains) ?? false
        }
    }

    /// The path in the spelling that may be sent, or `nil` when that text contains the account name.
    /// See `AccountNameMatcher` for how the name is looked for.
    private func sendablePath(lexical: [String], physical: [String]) -> String? {
        let sent = tildeForm(lexical: lexical, physical: physical) ?? "/" + lexical.joined(separator: "/")
        return accountNameMatcher.isIn(sent) ? nil : sent
    }

    private func tildeForm(lexical: [String], physical: [String]) -> String? {
        for candidate in [lexical, physical] {
            let folded = candidate.map(PathResolution.folded)
            for (home, foldedHome) in zip(homeForms, foldedHomeForms) where folded.starts(with: foldedHome) {
                let rest = candidate.dropFirst(home.count)
                return rest.isEmpty ? "~" : "~/" + rest.joined(separator: "/")
            }
        }
        return nil
    }
}
