import Foundation

/// The built in rules. Every risk and reason here was proposed to the user and
/// approved before being written. A rule describes the cost of removal, never
/// that an item is safe to delete, and the rule set is not exhaustive: an item
/// that matches nothing is simply not covered.
///
/// When several rules match one item the highest risk decides (see `RuleEngine`),
/// so a broad rule can never hide a riskier one for the same location.
public enum BuiltInRules {
    public static let all: [AdvisorRule] = [
        AdvisorRule(
            id: "docker.raw",
            title: "Docker disk image",
            risk: .high,
            reason: "Holds every Docker container, image and volume. Volumes may contain databases that exist nowhere else.",
            recovery: .notRecoverable,
            owner: OwningApp(name: "Docker", bundleIdentifier: "com.docker.docker"),
            pattern: .anywhere("Docker.raw", scope: .itself)),
        AdvisorRule(
            id: "ios.device-backups",
            title: "iPhone and iPad backups",
            risk: .high,
            reason: "A backup may be the only copy of a device's data.",
            recovery: .notRecoverable,
            pattern: .home("Library", "Application Support", "MobileSync", "Backup")),
        AdvisorRule(
            id: "git.repository",
            title: "Git repository history",
            risk: .high,
            reason: "The history may include commits that were never pushed anywhere. Removing it removes that work.",
            recovery: .notRecoverable,
            pattern: .anywhere(".git")),
        AdvisorRule(
            id: "homebrew.cellar",
            title: "Homebrew installed packages",
            risk: .high,
            reason: "These are the installed command line tools themselves. Removing them breaks the tools.",
            recovery: .downloadable,
            pattern: .absolute("opt", "homebrew", "Cellar")),
        AdvisorRule(
            id: "library.app-cache",
            title: "App cache",
            risk: .medium,
            reason: "The app usually recreates it, but it may download data again or lose copies kept for offline use.",
            recovery: .recreatedAutomatically,
            pattern: .home("Library", "Caches", "*")),
        AdvisorRule(
            id: "xcode.derived-data",
            title: "Xcode build products",
            risk: .medium,
            reason: "Xcode rebuilds it, but a large project can take a long time to build again.",
            recovery: .rebuildable,
            owner: OwningApp(name: "Xcode", bundleIdentifier: "com.apple.dt.Xcode"),
            pattern: .home("Library", "Developer", "Xcode", "DerivedData")),
        AdvisorRule(
            id: "cargo.registry",
            title: "Cargo package registry",
            risk: .medium,
            reason: "Downloaded again on the next build, which needs a network connection.",
            recovery: .downloadable,
            pattern: .home(".cargo", "registry")),
        AdvisorRule(
            id: "gradle.caches",
            title: "Gradle caches",
            risk: .medium,
            reason: "Downloaded again on the next build, which needs a network connection.",
            recovery: .downloadable,
            pattern: .home(".gradle", "caches")),
        AdvisorRule(
            id: "rustup.toolchains",
            title: "Rust toolchains",
            risk: .medium,
            reason: "Reinstalled by rustup, but Rust builds fail until that is done.",
            recovery: .downloadable,
            pattern: .home(".rustup", "toolchains")),
        AdvisorRule(
            id: "ollama.models",
            title: "Ollama models",
            risk: .medium,
            reason: "Each model must be pulled again, which is several gigabytes. A model you created yourself may exist nowhere else.",
            recovery: .downloadable,
            pattern: .home(".ollama", "models")),
        AdvisorRule(
            id: "homebrew.download-cache",
            title: "Homebrew download cache",
            risk: .low,
            reason: "Downloads that Homebrew fetches again when it needs them.",
            recovery: .downloadable,
            pattern: .home("Library", "Caches", "Homebrew")),
        AdvisorRule(
            id: "npm.cache",
            title: "npm package cache",
            risk: .low,
            reason: "Package downloads that npm fetches again when it needs them.",
            recovery: .downloadable,
            pattern: .home(".npm")),
        AdvisorRule(
            id: "uv.cache",
            title: "uv package cache",
            risk: .low,
            reason: "Package downloads that uv fetches again when it needs them.",
            recovery: .downloadable,
            pattern: .home(".cache", "uv")),
        AdvisorRule(
            id: "homebrew.other",
            title: "Homebrew files",
            risk: .high,
            reason: "Homebrew's own files and the settings and data of the tools it installed. Removing them can break those tools.",
            recovery: .notRecoverable,
            pattern: .absolute("opt", "homebrew")),
        AdvisorRule(
            id: "library.mail",
            title: "Mail data",
            risk: .high,
            reason: "Your email. Messages kept only on this Mac exist nowhere else.",
            recovery: .notRecoverable,
            owner: OwningApp(name: "Mail", bundleIdentifier: "com.apple.mail"),
            pattern: .home("Library", "Mail")),
        AdvisorRule(
            id: "library.messages",
            title: "Messages data",
            risk: .high,
            reason: "Your conversations and their attachments. They may exist nowhere else.",
            recovery: .notRecoverable,
            owner: OwningApp(name: "Messages", bundleIdentifier: "com.apple.MobileSMS"),
            pattern: .home("Library", "Messages")),
        AdvisorRule(
            id: "library.keychains",
            title: "Saved passwords and keys",
            risk: .high,
            reason: "Holds saved passwords, keys and certificates. Without it, apps and websites can lock you out.",
            recovery: .notRecoverable,
            pattern: .home("Library", "Keychains")),
        AdvisorRule(
            id: "library.app-support",
            title: "App data",
            risk: .high,
            reason: "An app's own settings, databases and documents. Removing it can lose your work or break the app.",
            recovery: .notRecoverable,
            pattern: .home("Library", "Application Support")),
        AdvisorRule(
            id: "library.containers",
            title: "App data",
            risk: .high,
            reason: "An app's private storage, which can hold your documents and settings. Removing it can lose your work or break the app.",
            recovery: .notRecoverable,
            pattern: .home("Library", "Containers")),
        AdvisorRule(
            id: "library.group-containers",
            title: "Shared app data",
            risk: .high,
            reason: "Storage that several apps share, which can hold your documents and settings. Removing it can lose your work or break them.",
            recovery: .notRecoverable,
            pattern: .home("Library", "Group Containers")),
        personalFolder("Documents"),
        personalFolder("Desktop"),
        personalFolder("Pictures"),
        personalFolder("Movies"),
        personalFolder("Music"),
        AdvisorRule(
            id: "home.downloads",
            title: "Downloaded file",
            risk: .medium,
            reason: "You may be able to download it again, but a file someone sent you or that left the web may exist only here.",
            recovery: .notRecoverable,
            pattern: .home("Downloads"),
            yieldsToProject: true),
        AdvisorRule(
            id: "apps.installed",
            title: "Installed app",
            risk: .medium,
            reason: "The app stops working until you install it again.",
            recovery: .downloadable,
            pattern: .absolute("Applications", "*")),
        AdvisorRule(
            id: "apps.installed-for-user",
            title: "Installed app",
            risk: .medium,
            reason: "The app stops working until you install it again.",
            recovery: .downloadable,
            pattern: .home("Applications", "*")),
        AdvisorRule(
            id: "library.logs",
            title: "App logs",
            risk: .low,
            reason: "Records of what apps did. Apps start new ones, but the old entries are gone.",
            recovery: .recreatedAutomatically,
            pattern: .home("Library", "Logs")),
    ]

    /// For items in a Git project. The engine finds the project; no path pattern can.
    static let projectFile = AdvisorRule(
        id: "project.file",
        title: "Project file",
        risk: .high,
        reason: "Part of a project you keep in Git. Removing it can break the project, and work that was not committed and pushed exists only here.",
        recovery: .notRecoverable,
        pattern: .home("*"))
    static let projectRebuildable = AdvisorRule(
        id: "project.rebuildable",
        title: "Rebuildable project files",
        risk: .medium,
        reason: "Your project's tools download or build it again, which takes time. The project does not run until then.",
        recovery: .rebuildable,
        pattern: .home("*"))

    private static func personalFolder(_ name: String) -> AdvisorRule {
        AdvisorRule(
            id: "home.\(name.lowercased())",
            title: "In your \(name) folder",
            risk: .high,
            reason: "A personal file that may exist nowhere else.",
            recovery: .notRecoverable,
            pattern: .home(name),
            yieldsToProject: true)
    }
}
