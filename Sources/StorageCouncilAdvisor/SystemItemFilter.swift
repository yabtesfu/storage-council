import Foundation

/// Recognizes items in system folders, so the lists can leave them out. The
/// user chose to hide all of `/Library` and `/private` on 2026-12-26, although
/// some software keeps its own files there.
///
/// This only decides what is listed. It is not a safety check: the cleanup
/// engine refuses protected locations itself, listed or not.
public struct SystemItemFilter: Sendable {
    /// Folders at the top of the disk that macOS manages.
    static let topFolders: Set<String> = [
        "system", "library", "private", "usr", "bin", "sbin", "cores", "dev", "mobilesoftwareupdate",
        ".previoussysteminformation", ".fseventsd", ".spotlight-v100", ".documentrevisions-v100", ".temporaryitems",
    ]

    /// Folders in the user's Library that macOS fills on its own. Folders
    /// that hold the user's data, such as Mail or Keychains, are not here.
    static let homeLibraryFolders: Set<String> = [
        "assistant", "assistants", "biome", "containermanager", "corefollowup", "daemon containers", "datadeliveryservices",
        "duetexpertcenter", "frontboard", "groupcontainersalias", "homeenergyd", "identityservices", "intelligenceplatform",
        "keyboardservices", "languagemodeling", "mediaanalysis", "metadata", "personalizationportrait", "privatecloudcompute",
        "responsekit", "safarisafebrowsing", "spotlight", "statuskit", "studentd", "suggestions", "trial", "unifiedassetframework",
    ]

    private let foldedHomes: [[String]]
    /// A file's flags, 0 when it cannot be read.
    private let flags: @Sendable (String) -> UInt32

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.init(home: home) { path in
            var info = stat()
            return lstat(path, &info) == 0 ? info.st_flags : 0
        }
    }

    init(home: URL, flags: @escaping @Sendable (String) -> UInt32) {
        self.flags = flags
        foldedHomes = PathResolution.forms(of: home).filter { !$0.isEmpty }.map { $0.map(PathResolution.folded) }
    }

    public func isSystemItem(path: String) -> Bool {
        guard let raw = PathResolution.components(of: path) else { return false }
        let folded = PathResolution.withoutDataVolume(PathResolution.lexical(raw)).map(PathResolution.folded)
        if let home = foldedHomes.first(where: { folded.starts(with: $0) }) {
            let inside = folded.dropFirst(home.count)
            if inside.count >= 2, inside.first == "library", let name = inside.dropFirst().first,
               Self.homeLibraryFolders.contains(name) || name.hasPrefix("com.apple.") {
                return true
            }
        } else if folded.starts(with: ["usr", "local"]) {
            // Holds software the user installed, unlike the rest of /usr.
            return false
        } else if let top = folded.first, Self.topFolders.contains(top) || top.hasPrefix(".com.apple.") {
            return true
        }
        // The mark macOS puts on files that System Integrity Protection guards.
        return flags(path) & UInt32(SF_RESTRICTED) != 0
    }
}
