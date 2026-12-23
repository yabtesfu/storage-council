import Foundation
@testable import StorageCouncilAdvisor

/// A fake machine inside a temporary folder: a users folder with the current
/// user's home and another user's, a system keychain folder and a photo library.
/// The fixture writes only inside the temporary folder.
final class Fixture {
    static let prefix = "StorageCouncilAdvisorTests-"

    /// Spelled through the `/var` link, so the physical path differs from this one.
    let root: URL
    let home: URL
    let usersFolder: URL
    let systemKeychains: URL
    /// The other user's folder name is precomposed (NFC).
    let otherUserName = "Jos\u{E9}"

    var homePath: String { home.path(percentEncoded: false) }

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: Self.prefix + UUID().uuidString, directoryHint: .isDirectory)
        usersFolder = root.appending(path: "Users", directoryHint: .isDirectory)
        home = usersFolder.appending(path: "casey", directoryHint: .isDirectory)
        systemKeychains = root.appending(path: "Library/Keychains", directoryHint: .isDirectory)

        var folders = ["Documents", "Library/Caches", "Library/Mail", "Library/Messages", "Library/Safari",
                       "Library/Calendars", "Library/Application Support/AddressBook", "Library/Keychains",
                       "Library/Containers/com.example.app", "Library/Group Containers", "Library/Mobile Documents",
                       "Library/CloudStorage", "Library/MailBackup", "Mail"]
        folders = folders.map { "Users/casey/" + $0 }
        folders += ["Users/\(otherUserName)/Documents", "Library/Keychains", "Photos/Trip.photoslibrary/database",
                    "Volumes/Backup/casey/Documents"]
        for folder in folders {
            try FileManager.default.createDirectory(
                at: root.appending(path: folder, directoryHint: .isDirectory), withIntermediateDirectories: true)
        }
    }

    func path(_ relative: String) -> String {
        var base = root.path(percentEncoded: false)
        while base.count > 1, base.hasSuffix("/") { base.removeLast() }
        return base + "/" + relative
    }

    func link(_ name: String, to target: String) throws {
        try FileManager.default.createSymbolicLink(atPath: path(name), withDestinationPath: target)
    }

    func filter() -> PrivacyFilter {
        PrivacyFilter(home: home, usersFolder: usersFolder, systemPrivateFolders: [systemKeychains],
                      accountNames: ["casey"])
    }

    func preparer() -> RequestPreparer {
        RequestPreparer(home: home, usersFolder: usersFolder, systemPrivateFolders: [systemKeychains],
                        accountNames: ["casey"])
    }

    /// Renames inside the fixture. Both ends must lie in the fixture's own folder.
    func rename(_ source: String, to destination: String) throws {
        let own = root.resolvingSymlinksInPath().pathComponents
        for path in [source, destination] {
            let parent = URL(filePath: path).deletingLastPathComponent().resolvingSymlinksInPath().pathComponents
            guard parent.starts(with: own) else { throw CocoaError(.fileWriteNoPermission) }
        }
        try FileManager.default.moveItem(atPath: source, toPath: destination)
    }

    /// Only a folder this fixture made, found by its name prefix and by its
    /// resolved location inside the temporary folder, is ever removed.
    deinit {
        let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().pathComponents
        let target = root.resolvingSymlinksInPath().pathComponents
        guard target.starts(with: temporary), target.count == temporary.count + 1,
              target.last?.hasPrefix(Self.prefix) == true
        else { return }
        try? FileManager.default.removeItem(at: root)
    }
}
