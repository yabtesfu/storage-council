import Foundation
import Testing
@testable import StorageCouncilAdvisor

@Suite struct PrivacyFilterTests {
    let fixture: Fixture
    let filter: PrivacyFilter

    init() throws {
        fixture = try Fixture()
        filter = fixture.filter()
    }

    private func isExcluded(_ path: String) -> Bool {
        if case .excluded = filter.assess(path: path) { return true }
        return false
    }

    private func sendable(_ path: String) -> String? {
        if case .sendable(let sent) = filter.assess(path: path) { return sent }
        return nil
    }

    // MARK: Private locations

    static let privateFolders = [
        "Users/casey/Library/Mail", "Users/casey/Library/Messages", "Users/casey/Library/Safari",
        "Users/casey/Library/Calendars", "Users/casey/Library/Application Support/AddressBook",
        "Users/casey/Library/Keychains", "Users/casey/Library/Containers",
        "Users/casey/Library/Group Containers", "Users/casey/Library/Mobile Documents",
        "Users/casey/Library/CloudStorage", "Library/Keychains",
    ]

    @Test(arguments: privateFolders)
    func excludesAPrivateFolderAndEverythingInsideIt(folder: String) {
        #expect(isExcluded(fixture.path(folder)))
        #expect(isExcluded(fixture.path(folder + "/anything/deeper.db")))
    }

    @Test(arguments: [
        "Users/casey/Library/MailBackup", "Users/casey/Library/Mail2/x", "Users/casey/Mail",
        "Users/casey/Library/Caches/Mail", "Users/casey/Documents/Library/Messages",
        "Users/casey/Library/Application Support/AddressBookExport", "Library/KeychainsOld/x",
    ])
    func keepsLookAlikesElsewhere(path: String) {
        #expect(!isExcluded(fixture.path(path)))
    }

    @Test func keepsTheFoldersAbovePrivateOnes() {
        #expect(!isExcluded(fixture.path("Users/casey/Library")))
        #expect(!isExcluded(fixture.path("Users/casey")))
        #expect(!isExcluded(fixture.path("Users")))
        #expect(!isExcluded("/"))
    }

    @Test func excludesAnyPhotosLibraryWhereverItIs() {
        #expect(isExcluded(fixture.path("Photos/Trip.photoslibrary")))
        #expect(isExcluded(fixture.path("Photos/Trip.photoslibrary/database/x")))
        #expect(isExcluded("/Volumes/Nowhere/Old Photos.PhotosLibrary/originals/a.heic"))
    }

    @Test func excludesOtherUsersHomesButNotTheCurrentOne() {
        #expect(isExcluded(fixture.path("Users/\(fixture.otherUserName)")))
        #expect(isExcluded(fixture.path("Users/\(fixture.otherUserName)/Documents/a.txt")))
        #expect(isExcluded(fixture.path("Users/Shared/x")))
        #expect(!isExcluded(fixture.path("Users/casey/Documents/a.txt")))
    }

    // MARK: Other spellings of the same folder

    @Test func ignoresLetterCase() {
        #expect(isExcluded(fixture.path("users/CASEY/library/MAIL/x")))
        #expect(isExcluded(fixture.path("USERS/\(fixture.otherUserName.uppercased())/documents")))
    }

    @Test func seesThroughTheDataVolumeForm() {
        let physical = fixture.root.resolvingSymlinksInPath().path(percentEncoded: false)
        #expect(isExcluded("/System/Volumes/Data" + physical + "/Users/casey/Library/Mail/x"))
        #expect(isExcluded("/System/Volumes/Data" + physical + "/Users/anyone/Documents/a.txt"))
    }

    @Test func seesThroughDotAndDotDotComponentsAndSlashes() {
        #expect(isExcluded(fixture.path("Users/casey/./Library/Mail")))
        #expect(isExcluded(fixture.path("Users/casey/Documents/../Library/Mail/x")))
        #expect(isExcluded(fixture.path("Users/casey/Library//Mail///x")))
        #expect(isExcluded(fixture.path("Users/casey/Library/Mail/")))
        #expect(isExcluded(fixture.path("Users/casey/Library/Caches/../../Library/Mail")))
        #expect(isExcluded(fixture.path("Users/casey/Documents/../../\(fixture.otherUserName)/Documents")))
    }

    @Test func seesThroughASymbolicLinkToTheFolder() throws {
        try fixture.link("mail-link", to: fixture.path("Users/casey/Library/Mail"))
        #expect(isExcluded(fixture.path("mail-link")))
        #expect(isExcluded(fixture.path("mail-link/inbox.db")))
        #expect(isExcluded(fixture.path("mail-link/not/there/yet")))
    }

    @Test func seesThroughASymbolicLinkToAnAncestor() throws {
        try fixture.link("library-link", to: fixture.path("Users/casey/Library"))
        try fixture.link("home-link", to: fixture.path("Users/casey"))
        try fixture.link("users-link", to: fixture.path("Users"))
        #expect(isExcluded(fixture.path("library-link/Mail/x")))
        #expect(isExcluded(fixture.path("home-link/Library/Messages")))
        #expect(isExcluded(fixture.path("users-link/\(fixture.otherUserName)/Documents")))
        #expect(!isExcluded(fixture.path("library-link/Caches")))
    }

    @Test func seesThroughARelativeLinkAndDotDotAfterALink() throws {
        try fixture.link("Users/casey/Documents/up", to: "../Library")
        #expect(isExcluded(fixture.path("Users/casey/Documents/up/Mail/x")))
        // `..` after a link goes to the link target's parent, not to the link's own folder.
        try fixture.link("Users/casey/Documents/mail-dir", to: fixture.path("Users/casey/Library/Mail"))
        #expect(isExcluded(fixture.path("Users/casey/Documents/mail-dir/../Mail/x")))
        #expect(isExcluded(fixture.path("Users/casey/Documents/mail-dir/../Messages/x")))
    }

    @Test func followsADanglingLinkIntoAPrivateFolder() throws {
        try fixture.link("dangling", to: fixture.path("Users/casey/Library/Mail/gone.db"))
        #expect(isExcluded(fixture.path("dangling")))
    }

    @Test func excludesLinkLoopsAndUnreadablePaths() throws {
        try fixture.link("loop-a", to: fixture.path("loop-b"))
        try fixture.link("loop-b", to: fixture.path("loop-a"))
        #expect(filter.assess(path: fixture.path("loop-a/x")) == .excluded(.unverifiablePath))
        #expect(filter.assess(path: "relative/path") == .excluded(.unverifiablePath))
        #expect(filter.assess(path: "") == .excluded(.unverifiablePath))
        #expect(filter.assess(path: "/tmp/a\u{0}b") == .excluded(.unverifiablePath))
    }

    @Test func seesThroughALinkToAPhotosLibraryUnderANeutralName() throws {
        try fixture.link("pics", to: fixture.path("Photos/Trip.photoslibrary"))
        #expect(isExcluded(fixture.path("pics/database/x")))
        #expect(isExcluded(fixture.path("pics")))
    }

    @Test func seesThroughALinkIntoAPrivateFolderMadeAfterTheFilter() throws {
        let newcomer = fixture.usersFolder.appending(path: "newcomer", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: newcomer, withIntermediateDirectories: true)
        let early = PrivacyFilter(home: newcomer, usersFolder: fixture.usersFolder, systemPrivateFolders: [])
        let mail = newcomer.appending(path: "Library/Mail", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: mail, withIntermediateDirectories: true)
        try fixture.link("late", to: mail.path(percentEncoded: false))
        // The folder did not exist when the filter was made, so only the names can catch this.
        #expect(early.assess(path: fixture.path("late/inbox.db")) == .excluded(.privateAppData))
    }

    @Test func readsDotDotAsTextAsWellAsThroughLinks() throws {
        // Read through the link, `..` leaves `Volumes` and the path is harmless. Read as
        // text it is Library/Mail, and that is the spelling that would be sent.
        try fixture.link("Users/casey/Library/elsewhere", to: fixture.path("Volumes/Backup"))
        #expect(isExcluded(fixture.path("Users/casey/Library/elsewhere/../Mail/x")))
    }

    @Test func ignoresLetterCaseInTheDataVolumePrefix() {
        let physical = fixture.root.resolvingSymlinksInPath().path(percentEncoded: false)
        #expect(isExcluded("/system/VOLUMES/data" + physical + "/Library/Keychains/x"))
    }

    @Test func holdsBackPathsThatReachAFolderByIdentity() {
        #expect(filter.assess(path: "/.vol/16777234/2/database") == .excluded(.unverifiablePath))
    }

    @Test func holdsBackALinkWhoseTargetIsNotValidUTF8() {
        let bad: [UInt8] = [0x2F, 0xFF, 0xFE, 0x2F, 0x78, 0x00]
        let made = bad.withUnsafeBufferPointer { buffer in
            buffer.withMemoryRebound(to: CChar.self) { symlink($0.baseAddress!, fixture.path("badlink")) }
        }
        #expect(made == 0)
        #expect(filter.assess(path: fixture.path("badlink/x")) == .excluded(.unverifiablePath))
    }

    @Test(.enabled(if: geteuid() != 0)) func excludesAPathWhoseParentCannotBeInspected() throws {
        let locked = fixture.path("Users/casey/Documents/locked")
        try FileManager.default.createDirectory(atPath: locked, withIntermediateDirectories: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked) }
        // Without search permission the links below it cannot be read, so the path cannot be placed.
        #expect(filter.assess(path: locked + "/child.txt") == .excluded(.unverifiablePath))
    }

    @Test func seesThroughUnicodeNormalizationForms() {
        let nfd = fixture.otherUserName.decomposedStringWithCanonicalMapping
        // Swift's == treats both forms as equal, so compare the scalars to be sure they differ.
        #expect(Array(nfd.unicodeScalars) != Array(fixture.otherUserName.unicodeScalars))
        // Neither path need exist for the name comparison to match.
        #expect(isExcluded(fixture.path("Users/\(nfd)/Documents")))
        #expect(isExcluded(fixture.path("Users/\(fixture.otherUserName)/Nowhere/at/all")))
        let accentedHome = PrivacyFilter(
            home: fixture.usersFolder.appending(path: "Jos\u{E9}"), usersFolder: fixture.usersFolder,
            systemPrivateFolders: [])
        #expect(accentedHome.assess(path: fixture.path("Users/\(nfd)/Library/Mail/x")) == .excluded(.privateAppData))
        #expect(accentedHome.assess(path: fixture.path("Users/\(nfd)/Documents/a")) == .sendable(path: "~/Documents/a"))
    }

    @Test func splitsOnTheSlashEvenWhenAMarkFollowsIt() {
        // Splitting on characters would fuse "/" and the combining acute into one
        // character, hide the boundary after "Mail" and miss the private folder.
        #expect(isExcluded(fixture.path("Users/casey/Library/Mail/") + "\u{301}x"))
        #expect(!isExcluded(fixture.path("Users/casey/Library/") + "\u{301}Mail"))
    }

    @Test func recognizesAFolderByIdentityWhenItsNameIsNotAMatch() throws {
        // A hard link to a directory is not possible, so rename the private folder: the
        // old name no longer matches but the folder keeps its identity.
        let original = fixture.path("Users/casey/Library/Mail")
        let filterBefore = fixture.filter()
        let renamed = fixture.path("Users/casey/Documents/renamed-mail")
        try fixture.rename(original, to: renamed)
        #expect(filterBefore.assess(path: renamed + "/x.db") == .excluded(.privateAppData))
        #expect(fixture.filter().assess(path: renamed + "/x.db") == .sendable(path: "~/Documents/renamed-mail/x.db"))
    }

    // MARK: How a path is sent

    @Test func sendsHomePathsInTheTildeForm() {
        #expect(sendable(fixture.path("Users/casey/Documents/a.txt")) == "~/Documents/a.txt")
        #expect(sendable(fixture.path("Users/casey")) == "~")
        #expect(sendable(fixture.path("Users/casey/Library/Caches/")) == "~/Library/Caches")
        #expect(sendable(fixture.path("Users/CASEY/documents/b")) == "~/documents/b")
        #expect(sendable(fixture.path("Users/casey/Documents/../Library/Caches/x")) == "~/Library/Caches/x")
    }

    @Test func sendsPhysicalAndDataVolumeSpellingsOfHomeInTheTildeForm() {
        let physical = fixture.root.resolvingSymlinksInPath().path(percentEncoded: false)
        #expect(sendable(physical + "/Users/casey/Documents/a") == "~/Documents/a")
        #expect(sendable("/System/Volumes/Data" + physical + "/Users/casey/Documents/a") == "~/Documents/a")
    }

    @Test func sendsOtherPathsAsTheyAreWithoutDotComponents() {
        #expect(sendable("/Applications/Xcode.app/./Contents") == "/Applications/Xcode.app/Contents")
        #expect(sendable("/opt/homebrew/Cellar/") == "/opt/homebrew/Cellar")
        #expect(sendable("/") == "/")
    }

    @Test func holdsBackAPathThatContainsTheAccountNameAnywhere() {
        let held: [String] = [
            "Volumes/Backup/casey/Documents", "Volumes/casey-backup/x", "Users/casey/Backups/casey/x",
            "Users/casey/Documents/Casey notes.txt", "Users/casey/Documents/notes-by-CASEY",
        ]
        for relative in held {
            #expect(filter.assess(path: fixture.path(relative)) == .excluded(.accountNameInPath), "\(relative)")
        }
        #expect(sendable(fixture.path("Volumes/Backup/other/Documents")) == fixture.path("Volumes/Backup/other/Documents"))
        #expect(sendable(fixture.path("Users/casey/Documents/notes.txt")) == "~/Documents/notes.txt")
    }

    @Test func alsoHoldsBackTheLoginNameWhenItDiffersFromTheHomeFolderName() {
        let named = PrivacyFilter(home: fixture.home, usersFolder: fixture.usersFolder, systemPrivateFolders: [],
                                  accountNames: ["casey", "qxz"])
        #expect(named.assess(path: fixture.path("Documents/QXZ-taxes.pdf")) == .excluded(.accountNameInPath))
        #expect(named.assess(path: fixture.path("Documents/taxes.pdf")) == .sendable(path: fixture.path("Documents/taxes.pdf")))
    }

    @Test func alsoHoldsBackTheLoginNameByDefault() {
        let defaults = PrivacyFilter(home: fixture.home, usersFolder: fixture.usersFolder, systemPrivateFolders: [])
        #expect(defaults.assess(path: fixture.path("Volumes/\(NSUserName())/x")) == .excluded(.accountNameInPath))
    }

    @Test func ignoresEmptyAccountNames() {
        let empty = PrivacyFilter(home: fixture.home, usersFolder: fixture.usersFolder, systemPrivateFolders: [],
                                  accountNames: ["", "  "])
        #expect(empty.assess(path: "/Applications/Xcode.app") == .sendable(path: "/Applications/Xcode.app"))
        #expect(empty.assess(path: "/") == .sendable(path: "/"))
    }

    @Test func sendsAHomeReachedThroughALinkInTheTildeForm() throws {
        try fixture.link("home-link", to: fixture.path("Users/casey"))
        #expect(sendable(fixture.path("home-link/Documents/a")) == "~/Documents/a")
    }

    @Test func excludesAnotherUsersHomeEvenWhenItDoesNotExist() {
        #expect(filter.assess(path: fixture.path("Users/ghost")) == .excluded(.privateAppData))
        #expect(filter.assess(path: fixture.path("Users/ghost/Desktop")) == .excluded(.privateAppData))
    }

    @Test func neverRevealsTheAccountNameOrTheHomeLocationInASentPath() throws {
        let paths = [
            fixture.path("Users/casey/Documents/a.txt"),
            fixture.path("Users/CASEY/Documents/a.txt"),
            fixture.root.resolvingSymlinksInPath().path(percentEncoded: false) + "/Users/casey/x",
            "/System/Volumes/Data" + fixture.root.resolvingSymlinksInPath().path(percentEncoded: false) + "/Users/casey/y",
        ]
        for path in paths {
            let sent = try #require(sendable(path))
            #expect(!sent.localizedCaseInsensitiveContains("casey"))
            #expect(!sent.contains(Fixture.prefix))
        }
    }

    // MARK: Production locations

    @Test func protectsTheSystemLocationsWithTheProductionDefaults() {
        let production = PrivacyFilter()
        #expect(production.assess(path: "/Library/Keychains/System.keychain") == .excluded(.privateAppData))
        #expect(production.assess(path: "/Users/zz-not-a-user/Documents/a") == .excluded(.privateAppData))
        #expect(production.assess(path: "/Applications/Xcode.app") == .sendable(path: "/Applications/Xcode.app"))
    }
}
