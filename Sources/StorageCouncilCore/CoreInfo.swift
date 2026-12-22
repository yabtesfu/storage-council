// Named CoreInfo, not StorageCouncilCore: a type that shares its module's name
// breaks module-qualified lookups such as `StorageCouncilCore.SomeType`.
public enum CoreInfo {
    /// Semantic version (MAJOR.MINOR.PATCH) of the core library.
    public static let version = "0.1.0"
}
