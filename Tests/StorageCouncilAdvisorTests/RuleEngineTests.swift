import Foundation
import Testing
@testable import StorageCouncilAdvisor

@Suite("Rule engine and built in rules")
struct RuleEngineTests {
    static let home = URL(filePath: "/private/tmp/advisor-tests-nohome/casey", directoryHint: .isDirectory)
    var homePath: String { Self.home.path(percentEncoded: false) }

    func engine(rules: [AdvisorRule] = BuiltInRules.all, running: Set<String> = []) -> RuleEngine {
        RuleEngine(rules: rules, home: Self.home, runningApps: FakeRunningApps(running: running))
    }

    func advice(_ path: String, running: Set<String> = []) -> RuleAdvice? {
        engine(running: running).advise(for: Requests.item(path))
    }

    // MARK: Each built in rule: a match and a look alike that must not match

    struct Case: Sendable, CustomTestStringConvertible {
        let id: String
        let risk: RemovalRisk
        let matches: [String]
        let lookAlikes: [String]
        var testDescription: String { id }
    }

    static let cases: [Case] = [
        Case(id: "docker.raw", risk: .high,
             matches: ["~/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw", "/Volumes/X/Docker.raw"],
             lookAlikes: ["~/Docker.raw.bak", "~/Library/Containers/com.docker.docker/Data/Docker.rawx", "~/NotDocker.raw"]),
        Case(id: "ios.device-backups", risk: .high,
             matches: ["~/Library/Application Support/MobileSync/Backup",
                       "~/Library/Application Support/MobileSync/Backup/00008110-0001"],
             lookAlikes: ["~/Library/Application Support/MobileSync", "~/Library/Application Support/MobileSync/Backups",
                          "~/Library/Application Support/OtherSync/Backup"]),
        Case(id: "git.repository", risk: .high,
             matches: ["~/Code/app/.git", "~/Code/app/.git/objects/ab", "/opt/src/.git"],
             lookAlikes: ["~/Code/app/.github", "~/Code/app/.gitignore", "~/Code/app/git", "~/Code/app/.git-old"]),
        Case(id: "homebrew.cellar", risk: .high,
             matches: ["/opt/homebrew/Cellar", "/opt/homebrew/Cellar/wget/1.25"],
             lookAlikes: ["/opt/homebrew/Caskroom", "/opt/homebrew", "/opt/homebrew/CellarOld", "~/opt/homebrew/Cellar"]),
        Case(id: "library.app-cache", risk: .medium,
             matches: ["~/Library/Caches/com.example.app", "~/Library/Caches/com.example.app/Data/blob"],
             lookAlikes: ["~/Library/Caches", "~/Library/Cache/com.example.app", "~/Library/Application Support/Caches/x",
                          "/Library/Caches/com.example.app"]),
        Case(id: "xcode.derived-data", risk: .medium,
             matches: ["~/Library/Developer/Xcode/DerivedData", "~/Library/Developer/Xcode/DerivedData/App-abc/Build"],
             lookAlikes: ["~/Library/Developer/Xcode/Archives", "~/Library/Developer/Xcode/DerivedDataOld",
                          "~/Library/Developer/DerivedData"]),
        Case(id: "cargo.registry", risk: .medium,
             matches: ["~/.cargo/registry", "~/.cargo/registry/cache/index"],
             lookAlikes: ["~/.cargo/bin", "~/.cargo", "~/.cargo/registry-old", "~/cargo/registry"]),
        Case(id: "gradle.caches", risk: .medium,
             matches: ["~/.gradle/caches", "~/.gradle/caches/modules-2"],
             lookAlikes: ["~/.gradle/wrapper", "~/.gradle", "~/.gradle/cachesx"]),
        Case(id: "rustup.toolchains", risk: .medium,
             matches: ["~/.rustup/toolchains", "~/.rustup/toolchains/stable-aarch64-apple-darwin"],
             lookAlikes: ["~/.rustup/settings.toml", "~/.rustup", "~/.rustup/toolchains-old"]),
        Case(id: "ollama.models", risk: .medium,
             matches: ["~/.ollama/models", "~/.ollama/models/blobs/sha256-ab"],
             lookAlikes: ["~/.ollama/id_ed25519", "~/.ollama", "~/.ollama/models-old"]),
        // Shadowed by library.app-cache, which is riskier; it still matches and is listed.
        Case(id: "homebrew.download-cache", risk: .low,
             matches: ["~/Library/Caches/Homebrew", "~/Library/Caches/Homebrew/downloads/abc"],
             lookAlikes: ["~/Library/Caches/Homebrewed", "~/Library/Homebrew", "~/.homebrew"]),
        Case(id: "npm.cache", risk: .low,
             matches: ["~/.npm", "~/.npm/_cacache/index-v5"],
             lookAlikes: ["~/.npmrc", "~/.npm-global", "~/npm"]),
        Case(id: "uv.cache", risk: .low,
             matches: ["~/.cache/uv", "~/.cache/uv/wheels-v5"],
             lookAlikes: ["~/.cache/uvx-old", "~/.cache", "~/.cache/pip", "~/.cache/uv2"]),
        // The levels below were approved by the user on 2026-12-26.
        Case(id: "homebrew.other", risk: .high,
             matches: ["/opt/homebrew/lib/x.dylib", "/opt/homebrew", "/opt/homebrew/Cellar/wget"],
             lookAlikes: ["/opt/homebrewed/x", "/opt/other", "~/opt/homebrew/x"]),
        Case(id: "library.mail", risk: .high,
             matches: ["~/Library/Mail", "~/Library/Mail/V10/x"], lookAlikes: ["~/Library/MailBackup", "~/Mail", "/Library/Mail"]),
        Case(id: "library.messages", risk: .high,
             matches: ["~/Library/Messages", "~/Library/Messages/chat.db"], lookAlikes: ["~/Library/Messages2", "~/Messages/x"]),
        Case(id: "library.keychains", risk: .high,
             matches: ["~/Library/Keychains", "~/Library/Keychains/login.keychain-db"], lookAlikes: ["~/Library/Keychain", "/Library/Keychains/x"]),
        Case(id: "library.app-support", risk: .high,
             matches: ["~/Library/Application Support", "~/Library/Application Support/Code/x"],
             lookAlikes: ["/Library/Application Support/x", "~/Library/Application Scripts/x", "~/Application Support/x"]),
        Case(id: "library.containers", risk: .high,
             matches: ["~/Library/Containers", "~/Library/Containers/com.example/Data"],
             lookAlikes: ["~/Library/Daemon Containers/x", "~/Library/ContainersOld/x", "~/Containers/x"]),
        Case(id: "library.group-containers", risk: .high,
             matches: ["~/Library/Group Containers", "~/Library/Group Containers/g/x"], lookAlikes: ["~/Library/GroupContainersAlias/x"]),
        Case(id: "home.documents", risk: .high,
             matches: ["~/Documents", "~/Documents/a/b.pdf"], lookAlikes: ["~/Documents Old/x", "~/Files/Documents/x", "/Users/Shared/Documents/x"]),
        Case(id: "home.desktop", risk: .high, matches: ["~/Desktop", "~/Desktop/a"], lookAlikes: ["~/Desktops/a"]),
        Case(id: "home.pictures", risk: .high, matches: ["~/Pictures", "~/Pictures/a"], lookAlikes: ["~/Picture/a"]),
        Case(id: "home.movies", risk: .high, matches: ["~/Movies", "~/Movies/a"], lookAlikes: ["~/Movie/a"]),
        Case(id: "home.music", risk: .high, matches: ["~/Music", "~/Music/a"], lookAlikes: ["~/Musical/a"]),
        Case(id: "home.downloads", risk: .medium, matches: ["~/Downloads", "~/Downloads/a.dmg"], lookAlikes: ["~/Download/a"]),
        Case(id: "apps.installed", risk: .medium,
             matches: ["/Applications/Docker.app", "/Applications/Docker.app/Contents/x"], lookAlikes: ["/Applications", "/Apps/x", "/System/Applications/Mail.app"]),
        Case(id: "apps.installed-for-user", risk: .medium, matches: ["~/Applications/Tool.app"], lookAlikes: ["~/Applications", "~/Apps/Tool.app"]),
        Case(id: "library.logs", risk: .low,
             matches: ["~/Library/Logs", "~/Library/Logs/app/x.log"], lookAlikes: ["~/Library/Logsx", "/Library/Logs/x", "~/Logs/x"]),
    ]

    func expand(_ path: String) -> String {
        path.hasPrefix("~/") ? homePath + String(path.dropFirst(1)) : path
    }

    @Test("matches its own location", arguments: cases)
    func matchesOwnLocation(_ testCase: Case) throws {
        for path in testCase.matches {
            let result = try #require(advice(expand(path)), "no rule matched \(path)")
            // A broader rule may decide when it carries a higher risk; the rule must at least have matched.
            let ids = [result.rule.id] + result.alsoMatched
            #expect(ids.contains(testCase.id), "\(testCase.id) did not match \(path)")
        }
        let rule = try #require(BuiltInRules.all.first { $0.id == testCase.id })
        #expect(rule.risk == testCase.risk)
        // The rule decides on its own location unless another rule also matches.
        let first = try #require(advice(expand(testCase.matches[0])))
        if first.alsoMatched.isEmpty { #expect(first.rule.id == testCase.id) }
    }

    @Test("does not match look alikes", arguments: cases)
    func rejectsLookAlikes(_ testCase: Case) {
        for path in testCase.lookAlikes {
            let result = advice(expand(path))
            let ids = result.map { [$0.rule.id] + $0.alsoMatched } ?? []
            #expect(!ids.contains(testCase.id), "\(testCase.id) wrongly matched \(path)")
        }
    }

    @Test("every built in rule has a case, a unique id, a reason and no claim of safety")
    func rulesAreWellFormed() {
        let ids = BuiltInRules.all.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(Set(ids) == Set(Self.cases.map(\.id)))
        for rule in BuiltInRules.all {
            #expect(!rule.reason.isEmpty && !rule.title.isEmpty)
            let words = rule.reason.lowercased()
            #expect(!words.contains(/\bsafe/), "\(rule.id) reads as a claim of safety")
        }
    }

    // MARK: Decision order

    @Test("the highest risk decides, so a broad rule cannot hide a warning")
    func highestRiskDecides() throws {
        // A repository inside an app cache is under a medium rule and a high rule.
        let result = try #require(advice(homePath + "/Library/Caches/com.example.app/checkout/.git/objects"))
        #expect(result.rule.id == "git.repository")
        #expect(result.verdict.risk == .high)
        #expect(result.alsoMatched == ["library.app-cache"])
    }

    @Test("a shared location of two rules reports both ids")
    func homebrewCacheIsCoveredByTheCacheRule() throws {
        // The approved rules give ~/Library/Caches/* medium and the Homebrew cache low,
        // so the broader, riskier rule decides and the Homebrew rule is only listed.
        let result = try #require(advice(homePath + "/Library/Caches/Homebrew/downloads/abc"))
        #expect(result.rule.id == "library.app-cache")
        #expect(result.alsoMatched == ["homebrew.download-cache"])
    }

    @Test("equal risk goes to the rule that names more, then to the lower id")
    func tieBreaks() throws {
        let broad = AdvisorRule(id: "b", title: "b", risk: .medium, reason: "r", recovery: .rebuildable,
                                pattern: .home("a", "*"))
        let narrow = AdvisorRule(id: "z", title: "z", risk: .medium, reason: "r", recovery: .rebuildable,
                                 pattern: .home("a", "named"))
        let twin = AdvisorRule(id: "a-twin", title: "t", risk: .medium, reason: "r", recovery: .rebuildable,
                               pattern: .home("a", "named"))
        let item = Requests.item(homePath + "/a/named/x")
        #expect(engine(rules: [broad, narrow]).advise(for: item)?.rule.id == "z")
        #expect(engine(rules: [narrow, twin, broad]).advise(for: item)?.rule.id == "a-twin")
    }

    @Test("an item no rule covers gets no advice")
    func noMatch() {
        #expect(advice(homePath + "/Unknown/2025.pdf") == nil)
    }

    // MARK: Pattern semantics

    @Test("scope itself ignores what is inside, scope itselfAndInside includes it")
    func scopes() {
        let itself = PathPattern.home("x", scope: .itself)
        let inside = PathPattern.home("x")
        #expect(itself.matches(folded: ["x"]))
        #expect(!itself.matches(folded: ["x", "y"]))
        #expect(inside.matches(folded: ["x", "y"]))
        #expect(!inside.matches(folded: []))
    }

    @Test("a leading anyDepth matches at any depth, including none")
    func anyDepth() {
        let pattern = PathPattern.anywhere("needle", scope: .itself)
        #expect(pattern.matches(folded: ["needle"]))
        #expect(pattern.matches(folded: ["a", "b", "needle"]))
        #expect(!pattern.matches(folded: ["a", "needle", "b"]))
        #expect(!pattern.matches(folded: ["a", "b"]))
    }

    @Test("matching ignores letter case")
    func caseInsensitive() throws {
        let result = try #require(advice(homePath + "/LIBRARY/caches/Com.Example"))
        #expect(result.rule.id == "library.app-cache")
    }

    @Test("matching ignores Unicode composition")
    func composition() throws {
        let rule = AdvisorRule(id: "accent", title: "t", risk: .medium, reason: "r", recovery: .rebuildable,
                               pattern: .home("Caf\u{E9}"))
        let decomposed = homePath + "/Cafe\u{301}/file"
        #expect(engine(rules: [rule]).advise(for: Requests.item(decomposed))?.rule.id == "accent")
    }

    @Test("a home pattern does not match the same names outside the home folder")
    func homeAnchored() {
        #expect(advice("/Users/someone-else/.npm/_cacache") == nil)
        #expect(advice("/opt/.npm") == nil)
    }

    @Test("the Data volume prefix is looked through")
    func dataVolumePrefix() throws {
        let result = try #require(advice("/System/Volumes/Data/opt/homebrew/Cellar/wget"))
        #expect(result.rule.id == "homebrew.cellar")
    }

    @Test("dot dot is applied before matching")
    func dotDotApplied() throws {
        let result = try #require(advice(homePath + "/Documents/../.npm/x"))
        #expect(result.rule.id == "npm.cache")
    }

    // MARK: Owning app

    @Test("a running owning app adds a note and leaves the risk alone")
    func runningAppNote() throws {
        let path = homePath + "/Library/Developer/Xcode/DerivedData/App-abc"
        let idle = try #require(advice(path))
        let busy = try #require(advice(path, running: ["com.apple.dt.Xcode"]))
        #expect(idle.runningNote == nil && !idle.owningAppRunning)
        #expect(busy.owningAppRunning)
        #expect(busy.runningNote == "Xcode is running and may be using this.")
        #expect(busy.verdict == idle.verdict)
    }

    @Test("a running owner of a rule that matched but did not decide still adds the note")
    func runningOwnerOfSecondaryRule() throws {
        let path = homePath + "/Library/Developer/Xcode/DerivedData/x/SourcePackages/pkg/.git/objects"
        let result = try #require(advice(path, running: ["com.apple.dt.Xcode"]))
        #expect(result.rule.id == "git.repository")
        #expect(result.runningNote == "Xcode is running and may be using this.")
    }

    @Test("a different running app adds no note")
    func otherAppRunning() throws {
        let busy = try #require(advice(homePath + "/Library/Developer/Xcode/DerivedData/x", running: ["com.docker.docker"]))
        #expect(busy.runningNote == nil)
    }

    @Test("the verdict names its rule as the source and carries no confidence")
    func verdictShape() throws {
        let result = try #require(advice(homePath + "/.npm"))
        #expect(result.verdict.source == .builtInRule(id: "npm.cache"))
        #expect(result.verdict.confidence == nil)
        #expect(result.verdict.risk == .low)
    }

    // MARK: Combining a rule with an AI answer

    private func ruleVerdict(_ risk: RemovalRisk) -> Verdict {
        Verdict(risk: risk, reason: "rule", source: .builtInRule(id: "x"))
    }

    private func aiVerdict(_ risk: RemovalRisk) -> Verdict {
        Verdict(risk: risk, reason: "ai", source: .aiProvider(.anthropic, model: "m", date: Date(timeIntervalSince1970: 0)),
                confidence: .medium)
    }

    @Test("the higher risk is shown and both reasons are kept when they differ")
    func combineDisagreement() throws {
        let low = try #require(Advice.combine(rule: ruleVerdict(.low), ai: aiVerdict(.high)))
        #expect(low.shown.reason == "ai")
        #expect(low.disagreement == Advice.Disagreement(rule: ruleVerdict(.low), ai: aiVerdict(.high)))

        let high = try #require(Advice.combine(rule: ruleVerdict(.high), ai: aiVerdict(.low)))
        #expect(high.shown.reason == "rule")
        #expect(high.disagreement?.ai.reason == "ai" && high.disagreement?.rule.reason == "rule")
    }

    @Test("equal risks show the rule and report no disagreement")
    func combineAgreement() throws {
        let advice = try #require(Advice.combine(rule: ruleVerdict(.medium), ai: aiVerdict(.medium)))
        #expect(advice.shown.reason == "rule")
        #expect(advice.disagreement == nil)
    }

    @Test("one source alone is shown as it is, and none gives nothing")
    func combineSingle() {
        #expect(Advice.combine(rule: nil, ai: aiVerdict(.low))?.shown.reason == "ai")
        #expect(Advice.combine(rule: ruleVerdict(.low), ai: nil)?.shown.reason == "rule")
        #expect(Advice.combine(rule: nil, ai: nil) == nil)
    }
}

@Suite("Rule engine and links")
struct RuleEngineLinkTests {
    func engine(_ fixture: Fixture) -> RuleEngine {
        RuleEngine(home: fixture.home, runningApps: NoRunningApps())
    }

    @Test("a link that makes a rule match as spelled but not in reality gives no verdict")
    func linkIntoOtherPlace() throws {
        let fixture = try Fixture()
        try fixture.link("Users/casey/.npm", to: fixture.path("Users/casey/Documents"))
        let item = Requests.item(fixture.path("Users/casey/.npm/chapter.docx"))
        #expect(engine(fixture).advise(for: item) == nil)
    }

    @Test("a link whose target also matches the rule keeps the verdict")
    func linkWithinTheSameRule() throws {
        let fixture = try Fixture()
        try FileManager.default.createDirectory(
            atPath: fixture.path("Users/casey/Library/Caches/real"), withIntermediateDirectories: true)
        try fixture.link("Users/casey/Library/Caches/alias", to: fixture.path("Users/casey/Library/Caches/real"))
        let item = Requests.item(fixture.path("Users/casey/Library/Caches/alias/blob"))
        #expect(engine(fixture).advise(for: item)?.rule.id == "library.app-cache")
    }

    @Test("a plain path with no links still matches")
    func noLinks() throws {
        let fixture = try Fixture()
        let item = Requests.item(fixture.path("Users/casey/Library/Caches/com.example.app"))
        #expect(engine(fixture).advise(for: item)?.rule.id == "library.app-cache")
    }

    @Test("a link from outside a rule's location into it gives no verdict as spelled")
    func linkIntoRuleLocation() throws {
        let fixture = try Fixture()
        try fixture.link("Users/casey/Documents/shortcut", to: fixture.path("Users/casey/Library/Caches"))
        let item = Requests.item(fixture.path("Users/casey/Documents/shortcut/com.example.app"))
        #expect(engine(fixture).advise(for: item) == nil)
    }
}
