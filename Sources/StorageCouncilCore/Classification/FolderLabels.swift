import Foundation

/// Folders whose purpose is known. A label applies to files inside the folder
/// whose type does not identify them; a file whose type is known keeps its
/// type's category. Where labelled folders are nested, the innermost label wins.
public enum FolderLabels {
    /// Standard macOS and developer tool locations for the given home folder.
    /// Folders that do not exist are ignored when a scan starts.
    public static func standard(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL: FileCategory] {
        var labels: [URL: FileCategory] = [:]
        func label(_ category: FileCategory, home homePaths: [String] = [], system systemPaths: [String] = []) {
            for path in homePaths {
                labels[home.appending(path: path, directoryHint: .isDirectory)] = category
            }
            for path in systemPaths {
                labels[URL(fileURLWithPath: path, isDirectory: true)] = category
            }
        }

        label(.caches, home: ["Library/Caches", ".cache", ".npm"], system: ["/Library/Caches", "/private/var/folders"])
        label(.appData,
              home: ["Library/Application Support", "Library/Containers", "Library/Group Containers"],
              system: ["/Library/Application Support"])
        label(.logs, home: ["Library/Logs"], system: [
            "/Library/Logs", "/private/var/log", "/private/var/db/diagnostics", "/private/var/db/uuidtext",
        ])
        label(.developerFiles, home: ["Library/Developer", ".cargo", ".rustup", ".gradle"], system: [
            "/Library/Developer", "/opt/homebrew",
        ])
        label(.aiModels, home: [".ollama/models", ".cache/huggingface", ".lmstudio/models"])
        // The Data volume's copy of /System holds downloaded system assets.
        label(.systemFiles, system: [
            "/System", "/System/Volumes/Data/System", "/private/var/vm", "/private/var/db",
        ])
        return labels
    }
}
