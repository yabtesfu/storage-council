import UniformTypeIdentifiers

/// Assigns categories from file name extensions. Never opens a file: reading
/// contents would be slow, and would download a cloud placeholder.
///
/// Explicit tables come first, for extensions the system type database gets
/// wrong on a typical Mac or does not know. After that, a file's category comes
/// from system type conformance. Types that installed apps declare are used as
/// well, so an extension with no table entry can sort differently on a Mac
/// with other apps installed.
///
/// Each copy has its own lookup cache. The scanner keeps one instance on its
/// coordinating task, so every lookup shares that cache and type database
/// queries stay off the worker threads.
struct FileTypeClassifier {
    private var cache: [String: FileCategory?] = [:]

    /// The category for a lowercased extension from `normalizedExtension(of:)`,
    /// or `nil` when the type does not identify the file.
    mutating func category(forExtension fileExtension: String) -> FileCategory? {
        if fileExtension.isEmpty { return nil }
        if let cached = cache[fileExtension] { return cached }
        let category = Self.lookUp(fileExtension)
        cache.updateValue(category, forKey: fileExtension)
        return category
    }

    /// A kind of bundle whose whole contents belong to one category, so an
    /// app's icons count as part of the app and not as images.
    struct BundleRule {
        let category: FileCategory
        /// Paths inside the bundle, any one of which shows the directory really
        /// is such a bundle. The extension alone is not enough: apps name their
        /// cache and support folders after bundle identifiers such as
        /// `com.example.app`.
        let markers: [String]
    }

    static func bundleRule(forExtension fileExtension: String) -> BundleRule? {
        switch fileExtension {
        // macOS apps keep Info.plist in Contents; iOS and simulator apps at the top.
        case "app": BundleRule(category: .apps, markers: ["Contents/Info.plist", "Info.plist"])
        case "sparsebundle": BundleRule(category: .diskImages, markers: ["Info.plist"])
        case "utm": BundleRule(category: .diskImages, markers: ["config.plist"])
        case "pvm": BundleRule(category: .diskImages, markers: ["config.pvs"])
        default: nil
        }
    }

    /// The extension, lowercased, or an empty string when the name has none.
    /// Anything longer than 12 characters, not purely letters and digits, or
    /// without a letter is treated as no extension. Numbered names such as
    /// rotated logs (`system.log.1`) say nothing about type, and version numbers such as
    /// `node-v22.3.0-darwin-arm64` and cache files named by a hash would
    /// otherwise fill the lookup cache.
    static func normalizedExtension(of fileExtension: String) -> String {
        let bytes = fileExtension.utf8
        guard bytes.count <= 12,
              bytes.allSatisfy({ isASCIILetter($0) || isASCIIDigit($0) }),
              bytes.contains(where: isASCIILetter)
        else { return "" }
        return fileExtension.lowercased()
    }

    private static func isASCIILetter(_ byte: UInt8) -> Bool {
        (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
    }

    private static func isASCIIDigit(_ byte: UInt8) -> Bool {
        (0x30...0x39).contains(byte)
    }

    private static func lookUp(_ fileExtension: String) -> FileCategory? {
        if untypedExtensions.contains(fileExtension) { return nil }
        if let category = extensionCategories[fileExtension] { return category }
        guard let type = UTType(filenameExtension: fileExtension), !type.isDynamic else { return nil }
        // Order matters: a .dmg conforms to both disk image and archive, and
        // JavaScript to both source code and executable.
        let rules: [(UTType, FileCategory)] = [
            (.diskImage, .diskImages),
            (.movie, .videos),
            (.audio, .audio),
            (.image, .images),
            (.archive, .archives),
            (.sourceCode, .developerFiles),
            (.executable, .developerFiles),
            (.pdf, .documents),
            (.presentation, .documents),
            (.spreadsheet, .documents),
            (.rtf, .documents),
            (.epub, .documents),
            (.log, .logs),
        ]
        return rules.first { type.conforms(to: $0.0) }?.1
    }

    /// Extensions whose system type is misleading here. `.bin` is declared as
    /// MacBinary, an old archive format, but on current Macs it is almost
    /// always raw data such as firmware or model weights.
    private static let untypedExtensions: Set<String> = ["bin"]

    private static let extensionCategories: [String: FileCategory] = {
        var table: [String: FileCategory] = [:]
        func assign(_ category: FileCategory, _ extensions: [String]) {
            for fileExtension in extensions { table[fileExtension] = category }
        }
        // `.raw` is declared as a Panasonic camera format, but on a Mac with
        // Docker the large `.raw` file is Docker's virtual disk.
        assign(.diskImages, ["raw", "qcow2", "vmdk", "vdi", "vhd", "vhdx", "asif"])
        // `.ts` is declared as MPEG transport stream video; TypeScript is far
        // more common. Camera recordings use `.mts` and `.m2ts`, which keep
        // their system type.
        assign(.developerFiles, [
            "ts", "tsx", "jsx", "map", "pyc", "pyi", "rs", "rlib", "rmeta", "dart", "jar", "class",
            "o", "a", "so", "dylib", "dll", "node", "wasm", "pcm", "metallib", "swiftmodule", "pack",
        ])
        assign(.aiModels, ["gguf", "safetensors", "onnx", "tflite", "pt", "pth", "ckpt", "mlmodel"])
        assign(.logs, ["log", "tracev3"])
        // Formats with no public parent type, or declared only by optional apps.
        assign(.documents, ["doc", "docx", "pages", "odt", "key", "ppt", "pptx", "numbers", "xls", "xlsx", "ods", "odp"])
        assign(.videos, ["mkv", "webm", "avi"])
        assign(.archives, ["rar", "zst", "7z", "xz"])
        return table
    }()
}
