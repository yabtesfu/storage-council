/// A group of files shown together. A category describes what a file is, never
/// whether it is safe to remove.
public enum FileCategory: String, CaseIterable, Sendable {
    case apps
    case videos
    case images
    case audio
    case documents
    case archives
    case diskImages
    case developerFiles
    case aiModels
    case logs
    case caches
    case appData
    case systemFiles
    case other

    public var title: String {
        switch self {
        case .apps: "Apps"
        case .videos: "Videos"
        case .images: "Images"
        case .audio: "Audio"
        case .documents: "Documents"
        case .archives: "Archives"
        case .diskImages: "Disk images"
        case .developerFiles: "Developer files"
        case .aiModels: "AI models"
        case .logs: "Logs"
        case .caches: "Caches and temporary files"
        case .appData: "App data"
        case .systemFiles: "System files"
        case .other: "Other"
        }
    }

    public var explanation: String {
        switch self {
        case .apps:
            "Applications, measured as a whole including everything inside each app."
        case .videos:
            "Movies and other video files."
        case .images:
            "Photos and other pictures, including images that apps keep for their own use."
        case .audio:
            "Music, recordings and other sound files."
        case .documents:
            "PDFs, word processing documents, spreadsheets, presentations and EPUB books."
        case .archives:
            "Compressed files such as .zip, .tar.gz and .7z files."
        case .diskImages:
            "Disk images such as .dmg and .iso files, and the virtual disks used by Docker and virtual machines."
        case .developerFiles:
            "Source code, compiled libraries and build output, plus developer tool folders such as Homebrew and Xcode's data."
        case .aiModels:
            "Model files used by local AI tools, such as .gguf and .safetensors files and Ollama's model folder."
        case .logs:
            "Records that apps and macOS write about what they did."
        case .caches:
            "Files that apps and macOS keep in cache and temporary folders. Apps can usually recreate these files, but not always."
        case .appData:
            "Files that apps keep in their support and container folders, such as settings, databases and downloaded content."
        case .systemFiles:
            "macOS files outside your home folder, such as the swap file, the sleep image and system databases."
        case .other:
            "Files that neither their type nor their folder identifies."
        }
    }
}

/// Space used by a group of files.
public struct SizeTotal: Sendable, Equatable {
    public internal(set) var fileCount = 0
    public internal(set) var logicalSize: Int64 = 0
    public internal(set) var allocatedSize: Int64 = 0

    public init() {}

    mutating func add(logical: Int64, allocated: Int64, files: Int = 1) {
        fileCount += files
        logicalSize += logical
        allocatedSize += allocated
    }

    mutating func add(_ other: SizeTotal) {
        add(logical: other.logicalSize, allocated: other.allocatedSize, files: other.fileCount)
    }
}
