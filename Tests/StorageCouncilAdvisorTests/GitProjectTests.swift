import Foundation
import Testing
@testable import StorageCouncilAdvisor

extension Fixture {
    /// Writes a file inside the fixture's own home folder.
    func write(_ relative: String, _ text: String = "x") throws {
        let file = home.appending(path: relative)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    /// Git's record files for a repository with one pushed branch.
    func repository(_ folder: String, url: String? = "git@github.com:someone/site.git", head: String = "aaa1", remote: String? = "aaa1") throws {
        try write(folder + "/.git/HEAD", "ref: refs/heads/main\n")
        try write(folder + "/.git/logs/HEAD", "0 \(head) A <a@b> 1 +0000\tcommit\n")
        try write(folder + "/.git/refs/heads/main", head + "\n")
        try write(folder + "/.git/config", "[core]\n\tbare = false\n" + (url.map { "[remote \"origin\"]\n\turl = \($0)\n" } ?? ""))
        if let remote { try write(folder + "/.git/refs/remotes/origin/main", remote + "\n") }
    }

    func membership(_ relative: String) -> ProjectMembership? {
        GitProjectFinder(home: home).membership(ofPath: path("Users/casey/" + relative))
    }
}

@Suite("Git projects")
struct GitProjectTests {
    let fixture: Fixture
    init() throws { fixture = try Fixture() }

    @Test("an item in a project, and the project folder itself, name the project")
    func findsTheProject() throws {
        try fixture.repository("Projects/site")
        try fixture.write("Projects/site/src/app.js")
        for item in ["Projects/site/src/app.js", "Projects/site"] {
            let found = try #require(fixture.membership(item))
            #expect(found.project.name == "site")
            #expect(found.project.isOnGitHub == true)
            #expect(found.project.mayHaveUnpushedCommits == false)
            #expect(found.project.lastActivity != nil)
            #expect(!found.isRebuildable)
        }
        #expect(fixture.membership("Projects") == nil)
        #expect(fixture.membership("Projects/site-notes.txt") == nil)
    }

    @Test("tools' repositories in Library and hidden folders, and a home folder kept in Git, are not projects",
          arguments: ["Library/Caches/tool", ".oh-my-zsh", ""])
    func ignoresToolRepositories(folder: String) throws {
        try fixture.repository(folder.isEmpty ? "." : folder)
        try fixture.write((folder.isEmpty ? "Notes" : folder) + "/file.txt")
        #expect(fixture.membership((folder.isEmpty ? "Notes" : folder) + "/file.txt") == nil)
    }

    @Test("a link into a project is not part of it")
    func ignoresLinks() throws {
        try fixture.repository("Projects/site")
        try fixture.write("Projects/site/a")
        try fixture.link("Users/casey/Documents/alias", to: fixture.path("Users/casey/Projects/site"))
        #expect(fixture.membership("Documents/alias/a") == nil)
    }

    @Test("a tool's folder is rebuildable only beside the file that proves it", arguments: [
        ("node_modules", "package.json", true), (".build", "Package.swift", true), ("target", "Cargo.toml", true),
        ("target", "pom.xml", true), ("target", "notes.txt", false), ("node_modules", "Cargo.toml", false),
    ])
    func rebuildable(folder: String, marker: String, expected: Bool) throws {
        try fixture.repository("Projects/site")
        try fixture.write("Projects/site/\(marker)")
        try fixture.write("Projects/site/\(folder)/x/y.bin")
        #expect(fixture.membership("Projects/site/\(folder)/x/y.bin")?.isRebuildable == expected)
        #expect(fixture.membership("Projects/site/\(folder)")?.isRebuildable == expected)
        #expect(fixture.membership("Projects/site/\(marker)")?.isRebuildable == false)
    }

    @Test("a package downloaded into a rebuildable folder belongs to the project that downloaded it")
    func nestedCheckout() throws {
        try fixture.repository("Projects/site")
        try fixture.write("Projects/site/Package.swift")
        try fixture.repository("Projects/site/.build/checkouts/other")
        let found = try #require(fixture.membership("Projects/site/.build/checkouts/other/file"))
        #expect(found.project.name == "site" && found.isRebuildable)
    }

    @Test("only github.com itself counts as GitHub", arguments: [
        ("git@github.com:a/b.git", true), ("https://github.com/a/b", true), ("ssh://git@github.com/a/b", true),
        ("https://token@GitHub.com/a/b", true), ("https://github.com.evil.example/a", false),
        ("https://gitlab.com/github.com/b", false), ("git@notgithub.com:a/b", false), ("/Volumes/x/github.com:b", false),
        // The user's SSH settings can give a host any name.
        ("git@github.com-work:a/b.git", nil), ("work:a/b.git", nil), ("ssh://git@work/a/b", nil),
    ])
    func hosts(url: String, expected: Bool?) throws {
        try fixture.repository("Projects/site", url: url)
        #expect(fixture.membership("Projects/site/a")?.project.isOnGitHub == expected)
    }

    @Test("a url outside a remote section does not count")
    func otherSections() throws {
        try fixture.repository("Projects/site", url: nil)
        try fixture.write("Projects/site/.git/config", "[submodule \"x\"]\n\turl = https://github.com/a/b\n")
        #expect(fixture.membership("Projects/site/a")?.project.isOnGitHub == false)
    }

    @Test("a commit no remote is known to have may be unpushed")
    func unpushed() throws {
        try fixture.repository("Projects/ahead", head: "bbb2", remote: "aaa1")
        #expect(fixture.membership("Projects/ahead/a")?.project.mayHaveUnpushedCommits == true)
        try fixture.repository("Projects/local", url: nil, remote: nil)
        #expect(fixture.membership("Projects/local/a")?.project.mayHaveUnpushedCommits == true)
        try fixture.repository("Projects/stashed")
        try fixture.write("Projects/stashed/.git/refs/stash", "ccc3\n")
        #expect(fixture.membership("Projects/stashed/a")?.project.mayHaveUnpushedCommits == true)
    }

    @Test("a branch behind its remote is not unpushed, as the remote's log shows")
    func behind() throws {
        try fixture.repository("Projects/site", head: "aaa1", remote: "bbb2")
        try fixture.write("Projects/site/.git/logs/refs/remotes/origin/main", "0 aaa1 A <a@b> 1 +0000\tpush\naaa1 bbb2 A <a@b> 2 +0000\tfetch\n")
        #expect(fixture.membership("Projects/site/a")?.project.mayHaveUnpushedCommits == false)
    }

    @Test("packed references are read, and a loose one replaces the packed one")
    func packed() throws {
        try fixture.write("Projects/site/.git/HEAD", "ref: refs/heads/main\n")
        try fixture.write("Projects/site/.git/config", "[core]\n")
        try fixture.write("Projects/site/.git/refs/tags/.keep")
        try fixture.write("Projects/site/.git/packed-refs", "# pack-refs with: peeled\naaa1 refs/heads/main\naaa1 refs/remotes/origin/main\n^fff\n")
        #expect(fixture.membership("Projects/site/a")?.project.mayHaveUnpushedCommits == false)
        try fixture.write("Projects/site/.git/refs/heads/main", "bbb2\n")
        #expect(fixture.membership("Projects/site/a")?.project.mayHaveUnpushedCommits == true)
    }

    @Test("records in a format this cannot read say so instead of guessing")
    func unknownFormat() throws {
        try fixture.repository("Projects/site")
        try fixture.write("Projects/site/.git/reftable/tables.list")
        let project = try #require(fixture.membership("Projects/site/a")?.project)
        #expect(project.mayHaveUnpushedCommits == nil)
    }

    @Test("a commit checked out without a branch may be unpushed, here or in a worktree")
    func detached() throws {
        try fixture.repository("Projects/site")
        try fixture.write("Projects/site/.git/HEAD", "aaa1\n")
        #expect(fixture.membership("Projects/site/a")?.project.mayHaveUnpushedCommits == false)
        try fixture.write("Projects/site/.git/HEAD", "ddd4\n")
        #expect(fixture.membership("Projects/site/a")?.project.mayHaveUnpushedCommits == true)
        try fixture.repository("Projects/other")
        try fixture.write("Projects/other/.git/worktrees/w/HEAD", "ddd4\n")
        #expect(fixture.membership("Projects/other/a")?.project.mayHaveUnpushedCommits == true)
    }

    @Test("a remote that is a folder proves nothing about commits elsewhere", arguments: ["/Users/casey/Backups/site.git", "../site.git", "file:///x/site.git"])
    func folderRemote(url: String) throws {
        try fixture.repository("Projects/site", url: url)
        let project = try #require(fixture.membership("Projects/site/a")?.project)
        #expect(project.mayHaveUnpushedCommits == nil && project.isOnGitHub == false)
    }

    @Test("commits a forced update removed from the remote do not count as pushed")
    func forcedUpdate() throws {
        try fixture.repository("Projects/site", head: "aaa1", remote: "bbb2")
        try fixture.write("Projects/site/.git/logs/refs/remotes/origin/main",
                          "0 aaa1 A <a@b> 1 +0000\tupdate by push\naaa1 bbb2 A <a@b> 2 +0000\tfetch: forced-update\n")
        #expect(fixture.membership("Projects/site/a")?.project.mayHaveUnpushedCommits == true)
    }

    @Test("a worktree whose repository is gone, or on another disk, is a project with unknown facts",
          arguments: ["/private/tmp/advisor-tests-nohome/gone/.git/worktrees/w", "/Volumes/Gone/site/.git/worktrees/w"])
    func lostRepository(target: String) throws {
        try fixture.write("Projects/site-app/.git", "gitdir: \(target)\n")
        let project = try #require(fixture.membership("Projects/site-app/a")?.project)
        #expect(project == GitProject(name: "site-app", isOnGitHub: nil, lastActivity: nil, mayHaveUnpushedCommits: nil))
    }

    @Test("records reached through a link are read, and a broken link still marks a project")
    func linkedRecords() throws {
        try fixture.repository("Projects/site")
        try fixture.write("Projects/linked/a")
        try fixture.link("Users/casey/Projects/linked/.git", to: fixture.path("Users/casey/Projects/site/.git"))
        let linked = try #require(fixture.membership("Projects/linked/a")?.project)
        #expect(linked.name == "linked" && linked.isOnGitHub == true && linked.mayHaveUnpushedCommits == false)
        try fixture.write("Projects/broken/a")
        try fixture.link("Users/casey/Projects/broken/.git", to: "/private/tmp/advisor-tests-nohome/gone/.git")
        let broken = try #require(fixture.membership("Projects/broken/a")?.project)
        #expect(broken.isOnGitHub == nil && broken.mayHaveUnpushedCommits == nil)
    }

    @Test("a remote written on one line is read")
    func oneLineRemote() throws {
        try fixture.repository("Projects/site")
        try fixture.write("Projects/site/.git/config", "[remote \"origin\"] url = git@github.com:a/b.git\n")
        #expect(fixture.membership("Projects/site/a")?.project.isOnGitHub == true)
    }

    @Test("more branches than can be read while the list is shown are unknown")
    func manyBranches() throws {
        try fixture.repository("Projects/site")
        for index in 0..<301 { try fixture.write("Projects/site/.git/refs/remotes/origin/b\(index)", "aaa1\n") }
        #expect(fixture.membership("Projects/site/a")?.project.mayHaveUnpushedCommits == nil)
    }

    @Test("records too large to read while the list is shown are unknown")
    func largeRecords() throws {
        try fixture.repository("Projects/site")
        try fixture.write("Projects/site/.git/packed-refs", String(repeating: "# filler\n", count: 250_000))
        #expect(fixture.membership("Projects/site/a")?.project.mayHaveUnpushedCommits == nil)
    }

    @Test("a file that is only in the cloud, too large, or not a file is not read")
    func readable() {
        var info = stat()
        info.st_mode = S_IFREG
        info.st_size = 10
        #expect(GitFiles.mayRead(info, limit: 10))
        #expect(!GitFiles.mayRead(info, limit: 9))
        info.st_flags = UInt32(SF_DATALESS)
        #expect(!GitFiles.mayRead(info, limit: 10))
        info.st_flags = 0
        info.st_mode = S_IFIFO
        #expect(!GitFiles.mayRead(info, limit: 10))
    }

    @Test("a worktree reads the shared records of its repository")
    func worktree() throws {
        try fixture.repository("Projects/site", head: "bbb2", remote: "aaa1")
        let records = fixture.path("Users/casey/Projects/site/.git/worktrees/site-app")
        try fixture.write("Projects/site/.git/worktrees/site-app/HEAD", "ref: refs/heads/app\n")
        try fixture.write("Projects/site/.git/worktrees/site-app/commondir", "../..\n")
        try fixture.write("Projects/site-app/.git", "gitdir: \(records)\n")
        let project = try #require(fixture.membership("Projects/site-app/a")?.project)
        #expect(project.name == "site-app")
        #expect(project.isOnGitHub == true)
        #expect(project.mayHaveUnpushedCommits == true)
    }

    // MARK: In rules and requests

    private func advice(_ relative: String) -> RuleAdvice? {
        RuleEngine(home: fixture.home, projects: GitProjectFinder(home: fixture.home))
            .advise(for: Requests.item(fixture.path("Users/casey/" + relative)))
    }

    @Test("project files are high, rebuildable ones medium, wherever the project is", arguments: ["Projects", "Documents", "Downloads"])
    func levels(parent: String) throws {
        try fixture.repository(parent + "/site")
        try fixture.write(parent + "/site/package.json")
        let file = try #require(advice(parent + "/site/video.mov"))
        #expect(file.rule.id == "project.file" && file.verdict.risk == .high && file.project?.name == "site")
        let module = try #require(advice(parent + "/site/node_modules/x/y.node"))
        #expect(module.rule.id == "project.rebuildable" && module.verdict.risk == .medium)
        #expect(advice(parent + "/site/.git/objects/pack")?.rule.id == "git.repository")
        // A riskier location keeps its level inside a rebuildable folder.
        #expect(advice(parent + "/site/node_modules/Docker.raw")?.verdict.risk == .high)
    }

    private func preparer() -> RequestPreparer {
        RequestPreparer(home: fixture.home, usersFolder: fixture.usersFolder, systemPrivateFolders: [fixture.systemKeychains],
                        accountNames: ["casey"], projects: GitProjectFinder(home: fixture.home))
    }

    @Test("only the approved facts about a project are sent")
    func sentFacts() throws {
        try fixture.repository("Projects/site", url: "https://secret-token@github.com/account-name/repo-name.git")
        let request = try preparer().prepare(
            items: [Requests.item(fixture.path("Users/casey/Projects/site/a.mov")), Requests.item(fixture.path("Users/casey/Documents/b"))],
            provider: .anthropic, model: "m")
        let rows = try #require(try JSONSerialization.jsonObject(with: Data(request.serializedRows.utf8)) as? [[String: Any]])
        let project = try #require(rows[0]["project"] as? [String: Any])
        #expect(Set(project.keys) == ["name", "onGitHub", "lastActivity", "mayHaveUnpushedCommits"])
        #expect(project["name"] as? String == "site" && project["onGitHub"] as? Bool == true)
        #expect(rows[1]["project"] == nil)
        for secret in ["secret-token", "account-name", "repo-name", "aaa1", "a@b"] {
            #expect(!request.serializedRows.contains(secret))
            #expect(!request.instruction.contains(secret))
        }
    }

    @Test("a project named after the account keeps its items on the Mac")
    func accountNameInProject() throws {
        try fixture.repository("Projects/casey-site")
        let request = try preparer().prepare(items: [Requests.item(fixture.path("Users/casey/Projects/casey-site/a"))],
                                             provider: .anthropic, model: "m")
        #expect(request.isEmpty && request.excluded.map(\.reason) == [.accountNameInPath])
    }
}

@Suite("Prompt and analysis")
struct AnalysisPreparationTests {
    private let today = Date(timeIntervalSince1970: 1_800_000_000)
    private var preparer: RequestPreparer {
        let today = today
        return RequestPreparer(home: URL(filePath: "/private/tmp/advisor-tests-nohome/casey"), usersFolder: URL(filePath: "/private/tmp/advisor-tests-nohome"),
                               systemPrivateFolders: [], accountNames: ["casey"], dates: NoDates(), now: { today })
    }
    private func items(_ count: Int, in folder: String = "Files") -> [AdvisorItem] {
        (0..<count).map { Requests.item("/private/tmp/advisor-tests-nohome/casey/\(folder)/item\($0)") }
    }

    @Test("the user's prompt replaces the suggested one and never the fixed part")
    func ownPrompt() throws {
        let request = try preparer.prepare(items: items(1), provider: .anthropic, model: "m", prompt: "  Answer in Amharic.\n")
        #expect(request.instruction == "Answer in Amharic.\n\n" + AdvisorInstruction.fixedPart(today: today))
        #expect(request.instruction.contains("Today is 2027-01-15"))
        let empty = try preparer.prepare(items: items(1), provider: .anthropic, model: "m", prompt: " \n ")
        #expect(empty.instruction == AdvisorInstruction.fixedPart(today: today))
    }

    @Test("hidden characters in a pasted prompt are sent as visible markers, and its lines are kept")
    func hiddenCharacters() throws {
        let request = try preparer.prepare(items: items(1), provider: .anthropic, model: "m", prompt: "One\u{202E}\n\n\tTwo\u{E0041}")
        #expect(request.instruction.hasPrefix("One<U+202E>\n\n\tTwo<U+E0041>\n\n"))
    }

    @Test("a prompt over the limit is refused, not cut")
    func longPrompt() throws {
        let limit = AdvisorInstruction.maximumPromptLength
        _ = try preparer.prepare(items: items(1), provider: .anthropic, model: "m", prompt: String(repeating: "a", count: limit))
        #expect(throws: PrepareError.promptTooLong(limit: limit)) {
            try preparer.prepare(items: items(1), provider: .anthropic, model: "m", prompt: String(repeating: "a", count: limit + 1))
        }
    }

    @Test("another prompt changes the instruction and nothing else")
    func replacing() throws {
        let analysis = try preparer.prepareAnalysis(items: items(60), provider: .openAI, model: "m")
        let replaced = try preparer.replacingPrompt(of: analysis.requests, with: "New.")
        #expect(replaced.allSatisfy { $0.instruction.hasPrefix("New.\n\n") })
        #expect(replaced.map(\.rows) == analysis.requests.map(\.rows))
        #expect(replaced.map(\.serializedRows) == analysis.requests.map(\.serializedRows))
        #expect(replaced.map(\.includedItems) == analysis.requests.map(\.includedItems))
    }

    @Test("an analysis covers every sendable item once, in order, and leaves private ones out")
    func batches() throws {
        let analysis = try preparer.prepareAnalysis(items: items(70) + items(3, in: "Library/Mail") + items(50, in: "More"), provider: .anthropic, model: "m")
        #expect(analysis.requests.map(\.rows.count) == [50, 50, 20])
        #expect(analysis.requests.allSatisfy { $0.rows.map(\.id) == Array($0.rows.indices) })
        #expect(analysis.requests.flatMap(\.includedItems) == items(70) + items(50, in: "More"))
        #expect(analysis.excluded.count == 3)
        #expect(analysis.requests.allSatisfy { !$0.serializedRows.contains("Library/Mail") })
        #expect(try preparer.prepareAnalysis(items: items(2, in: "Library/Mail"), provider: .anthropic, model: "m").requests.isEmpty)
    }

    @Test("what an item is comes from the answer when it is readable, and is never required")
    func what() throws {
        let request = try preparer.prepare(items: items(4), provider: .anthropic, model: "m")
        func entry(_ id: Int, _ what: String) -> String { #"{"id": \#(id), \#(what)"risk": "low", "reason": "r", "confidence": "low"}"# }
        let text = "[" + [entry(0, #""what": "A \u202Eproject video", "#), entry(1, ""), entry(2, #""what": 5, "#),
                          entry(3, #""what": "\#(String(repeating: "a", count: 401))", "#)].joined(separator: ",") + "]"
        #expect(try AnswerParser.parse(text, for: request, date: today).map(\.what) == ["A project video", nil, nil, nil])
    }
}

@Suite("System files")
struct SystemItemFilterTests {
    private let home = "/private/tmp/advisor-tests-nohome/casey"
    private var filter: SystemItemFilter { SystemItemFilter(home: URL(filePath: home, directoryHint: .isDirectory)) }

    @Test("macOS's own folders are system files", arguments: [
        "/System/Volumes/Data/System/Library/x", "/Library/Developer/CommandLineTools", "/private/var/db/x", "/System/Volumes/Data/private/var/vm/sleepimage",
        "/usr/share/x", "/.fseventsd/x", "/private/tmp/advisor-tests-nohome/casey/Library/Biome/x",
        "/private/tmp/advisor-tests-nohome/casey/Library/com.apple.aiml.instrumentation",
    ])
    func system(path: String) { #expect(filter.isSystemItem(path: path)) }

    @Test("a file that System Integrity Protection guards is a system file anywhere")
    func restricted() {
        let filter = SystemItemFilter(home: URL(filePath: home)) { $0 == "/Applications/Guarded.app" ? UInt32(SF_RESTRICTED) : UInt32(UF_HIDDEN) }
        #expect(filter.isSystemItem(path: "/Applications/Guarded.app"))
        #expect(!filter.isSystemItem(path: "/Applications/Other.app"))
    }

    @Test("apps the user installed and the user's own data are not", arguments: [
        "/Applications/Docker.app", "/opt/homebrew/Cellar/wget", "/usr/local/bin/tool", "/System/Volumes/Data/usr/local/lib/x", "/Users/Shared/game", "/LibraryBackup/x", "/Volumes/Library/x",
    ])
    func installed(path: String) { #expect(!filter.isSystemItem(path: path)) }

    @Test("the user's own data in the home folder is not", arguments: [
        "Library/Mail/x", "Library/Messages/chat.db", "Library/Keychains/x", "Library/Application Support/Biome/x", "Library/Caches/com.apple.Safari",
        "Library/Containers/com.apple.Notes", "Library/Mobile Documents/x", "Library", "Biome/x", "Documents/System/x",
    ])
    func home(relative: String) { #expect(!filter.isSystemItem(path: home + "/" + relative)) }
}
