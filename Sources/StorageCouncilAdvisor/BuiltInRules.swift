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
    ]
}
