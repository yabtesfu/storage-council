import Foundation
import Synchronization

/// What the Mac's own files say about a Git project. No command is run, and
/// the only file contents read are Git's own records inside `.git`.
public struct GitProject: Equatable, Sendable {
    /// The project folder's name.
    public let name: String
    /// `nil` when it cannot be told, such as for a host name set up in the
    /// user's SSH settings.
    public let isOnGitHub: Bool?
    /// When Git last recorded a commit, checkout, pull or similar here.
    public let lastActivity: Date?
    /// Whether a branch, the stash or a detached checkout holds commits no
    /// remote is known to have. `nil` when Git's records cannot tell. A branch
    /// replaced by a forced push from this Mac is the one case this misses,
    /// because Git's log does not mark it.
    public let mayHaveUnpushedCommits: Bool?

    public init(name: String, isOnGitHub: Bool?, lastActivity: Date?, mayHaveUnpushedCommits: Bool?) {
        self.name = name
        self.isOnGitHub = isOnGitHub
        self.lastActivity = lastActivity
        self.mayHaveUnpushedCommits = mayHaveUnpushedCommits
    }
}

public struct ProjectMembership: Equatable, Sendable {
    public let project: GitProject
    /// Inside a folder the project's tools create again, such as `node_modules`.
    public let isRebuildable: Bool

    public init(project: GitProject, isRebuildable: Bool) {
        self.project = project
        self.isRebuildable = isRebuildable
    }
}

public protocol ProjectFinder: Sendable {
    /// The project the item belongs to, or is.
    func membership(ofPath path: String) -> ProjectMembership?
}

public struct NoProjects: ProjectFinder {
    public init() {}
    public func membership(ofPath path: String) -> ProjectMembership? { nil }
}

/// Finds the Git project around an item in the home folder.
///
/// `~/Library` and hidden folders such as `~/.cargo` are not searched: the
/// repositories in them belong to tools, not to the user's own work.
public final class GitProjectFinder: ProjectFinder {
    /// Folders a build tool creates again, with the files beside them that prove it.
    static let rebuildableFolders: [String: [String]] = [
        "node_modules": ["package.json"],
        ".build": ["Package.swift"],
        "target": ["Cargo.toml", "pom.xml"],
    ]

    private let foldedHomes: [[String]]
    /// Many listed items share a project, so its records are read once a minute at most.
    private let cache = Mutex<[String: (project: GitProject, read: ContinuousClock.Instant)]>([:])
    private static let cacheLifetime: Duration = .seconds(60)

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        foldedHomes = PathResolution.forms(of: home).filter { !$0.isEmpty }.map { $0.map(PathResolution.folded) }
    }

    public func membership(ofPath path: String) -> ProjectMembership? {
        guard let raw = PathResolution.components(of: path) else { return nil }
        let spelled = PathResolution.withoutDataVolume(PathResolution.lexical(raw))
        guard let inside = insideHome(spelled), let first = inside.first, first != "library", !first.hasPrefix("."),
              // An item reached through a link inside the home folder lives somewhere else.
              let physical = PathResolution.physical(raw).map(PathResolution.withoutDataVolume), insideHome(physical) == inside
        else { return nil }
        let homeCount = spelled.count - inside.count

        // Packages a tool downloaded into a rebuildable folder can be
        // repositories themselves, so the search starts above that folder.
        let rebuildable = spelled.indices.dropFirst(homeCount).first { index in
            guard let markers = Self.rebuildableFolders[spelled[index]] else { return false }
            let parent = Self.path(spelled[..<index])
            return markers.contains { GitFiles.isRegularFile(parent + "/" + $0) }
        }
        var end = rebuildable ?? spelled.count
        while end > homeCount {
            let root = Self.path(spelled[..<end])
            if let folders = GitFiles(root: root) {
                return ProjectMembership(project: project(at: root, name: spelled[end - 1], folders), isRebuildable: rebuildable != nil)
            }
            end -= 1
        }
        return nil
    }

    /// The folded components below the home folder, or `nil` outside it.
    private func insideHome(_ components: [String]) -> [String]? {
        let folded = components.map(PathResolution.folded)
        return foldedHomes.first { folded.starts(with: $0) }.map { Array(folded.dropFirst($0.count)) }
    }

    private static func path(_ components: ArraySlice<String>) -> String { "/" + components.joined(separator: "/") }

    private func project(at root: String, name: String, _ files: GitFiles) -> GitProject {
        let now = ContinuousClock.now
        if let known = cache.withLock({ $0[root] }), now - known.read < Self.cacheLifetime { return known.project }
        let project = GitProject(name: name, isOnGitHub: files.isOnGitHub, lastActivity: files.lastActivity,
                                 mayHaveUnpushedCommits: files.mayHaveUnpushedCommits)
        cache.withLock { $0[root] = (project, now) }
        return project
    }
}

/// Git's record files for one working folder.
struct GitFiles {
    /// `nil` when the folder is a project whose records are elsewhere and
    /// gone, on another volume, or not downloaded. Every fact is then unknown.
    private let records: Records?

    private struct Records {
        /// This working folder's own records: `HEAD` and its log.
        let own: String
        /// The records all worktrees of a repository share: configuration and branches.
        let shared: String
    }

    // The records are read while the list is shown, so a repository with
    // very large ones gives "unknown" instead of a pause.
    private static let largestReferenceList: Int64 = 2_000_000
    private static let mostReferenceFiles = 300
    private static let mostLogBytes: Int64 = 4_000_000

    /// `nil` when `root` is not the top of a working folder.
    init?(root: String) {
        let dotGit = root + "/.git"
        var info = stat()
        guard lstat(dotGit, &info) == 0 else { return nil }
        if info.st_mode & S_IFMT == S_IFLNK {
            // Some tools link the records. A link to another disk is not followed.
            guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: dotGit) else { return nil }
            guard !target.hasPrefix("/Volumes/"), stat(dotGit, &info) == 0 else { records = nil; return }
        }
        let own: String
        switch info.st_mode & S_IFMT {
        case S_IFDIR:
            guard !Self.isPlaceholder(info) else { records = nil; return }
            guard Self.isRegularFile(dotGit + "/HEAD") else { return nil }
            own = dotGit
        case S_IFREG:
            // A worktree or submodule: the file names the folder.
            guard let text = Self.text(dotGit, limit: 8_192), text.hasPrefix("gitdir:") else { return nil }
            let target = text.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !target.isEmpty else { return nil }
            own = target.hasPrefix("/") ? target : root + "/" + target
            // A disk that is slow or gone would hold up the list.
            guard !own.hasPrefix("/Volumes/"), Self.isRegularFile(own + "/HEAD") else { records = nil; return }
        default:
            return nil
        }
        var shared = own
        if let common = Self.text(own + "/commondir", limit: 8_192)?.trimmingCharacters(in: .whitespacesAndNewlines), !common.isEmpty {
            shared = common.hasPrefix("/") ? common : own + "/" + common
        }
        records = Records(own: own, shared: shared)
    }

    var lastActivity: Date? {
        guard let records else { return nil }
        for name in ["/logs/HEAD", "/HEAD"] {
            if let date = FileSystemDates().dates(atPath: records.own + name).modified { return date }
        }
        return nil
    }

    /// The addresses in the configuration's remote sections, or `nil` when it cannot be read.
    private var remotes: [String]? {
        guard let records, let config = Self.text(records.shared + "/config", limit: 1_000_000) else { return nil }
        var isInRemote = false
        var remotes: [String] = []
        for line in config.split(whereSeparator: \.isNewline) {
            var line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                isInRemote = line.lowercased().hasPrefix("[remote ")
                // A setting may follow on the same line.
                guard let end = line.lastIndex(of: "]") else { continue }
                line = String(line[line.index(after: end)...])
            }
            if isInRemote, let equals = line.firstIndex(of: "="),
                      line[..<equals].trimmingCharacters(in: .whitespaces).lowercased() == "url" {
                remotes.append(line[line.index(after: equals)...].trimmingCharacters(in: CharacterSet(charactersIn: " \t\"")))
            }
        }
        return remotes
    }

    var isOnGitHub: Bool? {
        guard let remotes else { return nil }
        let answers = remotes.map(Self.isGitHub)
        if answers.contains(true) { return true }
        return answers.contains(nil) ? nil : false
    }

    /// `nil` for an SSH address whose host may be a name from the user's SSH
    /// settings, such as `github.com-work`.
    static func isGitHub(_ remote: String) -> Bool? {
        guard let host = host(of: remote) else { return false }
        if ["github.com", "www.github.com", "ssh.github.com"].contains(host) { return true }
        let usesSSH = !remote.contains("://") || remote.lowercased().hasPrefix("ssh://")
        return usesSSH && (!host.contains(".") || host.hasPrefix("github.com-")) ? nil : false
    }

    /// The host of `https://host/path`, `ssh://user@host/path` or
    /// `user@host:path`, and `nil` for a folder on this Mac.
    static func host(of remote: String) -> String? {
        if remote.contains("://") { return URLComponents(string: remote)?.host.flatMap { $0.isEmpty ? nil : $0.lowercased() } }
        guard let colon = remote.firstIndex(of: ":"), !remote[..<colon].contains("/") else { return nil }
        return remote[..<colon].split(separator: "@").last?.lowercased()
    }

    /// Compares every branch, the stash and every detached checkout with the
    /// commits a remote is known to have had: its branches now, and those its
    /// logs mention since the last forced update.
    var mayHaveUnpushedCommits: Bool? {
        // A remote that is a folder may be on this very Mac.
        guard let records, let remotes, remotes.allSatisfy({ Self.host(of: $0) != nil }) else { return nil }
        var info = stat()
        // The newer reference format is a binary table this does not read.
        guard lstat(records.shared + "/reftable", &info) != 0 else { return nil }
        var local: Set<String> = []
        var remote: Set<String> = []
        func add(_ commit: Substring, for name: String) {
            if name.hasPrefix("refs/heads/") || name == "refs/stash" { local.insert(String(commit)) }
            if name.hasPrefix("refs/remotes/") { remote.insert(String(commit)) }
        }

        if lstat(records.shared + "/worktrees", &info) == 0, Self.isPlaceholder(info) { return nil }
        let worktrees = (try? FileManager.default.contentsOfDirectory(atPath: records.shared + "/worktrees")) ?? []
        guard worktrees.count <= Self.mostReferenceFiles else { return nil }
        let heads = [records.own + "/HEAD", records.shared + "/HEAD"] + worktrees.map { records.shared + "/worktrees/" + $0 + "/HEAD" }
        for head in heads where Self.isRegularFile(head) {
            guard let text = Self.text(head, limit: 8_192) else { return nil }
            // `ref: …` points at a branch, which is listed itself.
            if !text.hasPrefix("ref:"), let commit = text.split(whereSeparator: \.isWhitespace).first { local.insert(String(commit)) }
        }

        var seen: Set<String> = []
        guard let loose = Self.files(in: records.shared + "/refs") else { return nil }
        for name in loose {
            guard let text = Self.text(records.shared + "/refs/" + name, limit: 8_192) else { return nil }
            guard !text.hasPrefix("ref:"), let commit = text.split(whereSeparator: \.isWhitespace).first else { continue }
            seen.insert("refs/" + name)
            add(commit, for: "refs/" + name)
        }
        if lstat(records.shared + "/packed-refs", &info) == 0 {
            guard let packed = Self.text(records.shared + "/packed-refs", limit: Self.largestReferenceList) else { return nil }
            for line in packed.split(separator: "\n") where !line.hasPrefix("#") && !line.hasPrefix("^") {
                let parts = line.split(separator: " ", maxSplits: 1)
                // A loose reference replaces the packed one of the same name.
                guard parts.count == 2, !seen.contains(String(parts[1])) else { continue }
                add(parts[0], for: String(parts[1]))
            }
        }
        if local.isSubset(of: remote) { return false }
        var logBytes = Self.mostLogBytes
        for name in Self.files(in: records.shared + "/logs/refs/remotes") ?? [] {
            guard let log = Self.text(records.shared + "/logs/refs/remotes/" + name, limit: logBytes) else { continue }
            logBytes -= Int64(log.utf8.count)
            var known: Set<String> = []
            for line in log.split(separator: "\n") {
                let commits = line.split(separator: " ", maxSplits: 2).prefix(2).map(String.init)
                // The remote dropped what it had before.
                if line.contains("forced-update") { known = Set(commits.suffix(1)) } else { known.formUnion(commits) }
            }
            remote.formUnion(known)
        }
        return !local.isSubset(of: remote)
    }

    // MARK: Reading

    static func isRegularFile(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }

    /// In the cloud only: reading it would download it.
    static func isPlaceholder(_ info: stat) -> Bool { info.st_flags & UInt32(SF_DATALESS) != 0 }

    static func mayRead(_ info: stat, limit: Int64) -> Bool {
        info.st_mode & S_IFMT == S_IFREG && info.st_size <= limit && !isPlaceholder(info)
    }

    /// The text of a regular file on this Mac. A larger file, a pipe and a
    /// cloud placeholder give `nil`.
    private static func text(_ path: String, limit: Int64) -> String? {
        var info = stat()
        guard stat(path, &info) == 0, mayRead(info, limit: limit), let data = FileManager.default.contents(atPath: path) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// Paths of the files under `folder`, relative to it. `nil` when it
    /// cannot be listed, is a cloud placeholder, or holds too many.
    private static func files(in folder: String) -> [String]? {
        var info = stat()
        guard stat(folder, &info) == 0, !isPlaceholder(info), let entries = FileManager.default.enumerator(atPath: folder) else { return nil }
        var files: [String] = []
        for case let name as String in entries where isRegularFile(folder + "/" + name) && !name.hasSuffix(".DS_Store") {
            files.append(name)
            if files.count > mostReferenceFiles { return nil }
        }
        return files
    }
}
