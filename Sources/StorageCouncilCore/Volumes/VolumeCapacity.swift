import Foundation

/// Capacity of the volume that contains a given URL, in bytes.
///
/// On APFS every volume in a container draws from the container's shared free
/// space. `total` is therefore the container's capacity, and `total - available`
/// includes other volumes in the container (system, VM, Preboot), not only the
/// volume that holds the URL.
public struct VolumeCapacity: Sendable, Equatable {
    public let volumeName: String
    public let total: Int64
    /// Free space as the file system reports it, excluding purgeable space.
    public let available: Int64
    /// Free space available for data the user asked to save, including purgeable
    /// space the system would reclaim first. This is the figure Finder shows.
    /// `nil` when the volume does not report it.
    public let availableForImportantUsage: Int64?
}

public enum VolumeCapacityError: Error, Equatable {
    /// The volume did not report a value required to describe its capacity.
    case valueUnavailable(String)
}

extension VolumeCapacity {
    /// Reads the capacity of the volume containing `url`. Reads no file contents.
    ///
    /// - Throws: The underlying Cocoa error when `url` does not exist or cannot be
    ///   queried, or `VolumeCapacityError.valueUnavailable` when a required value
    ///   is missing.
    public static func read(containing url: URL) throws -> VolumeCapacity {
        // URL caches resource values per instance. A caller that polls free
        // space with the same URL would otherwise keep getting the first reading.
        var url = url
        url.removeAllCachedResourceValues()

        let values = try url.resourceValues(forKeys: [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
        ])

        guard let name = values.volumeName else {
            throw VolumeCapacityError.valueUnavailable(URLResourceKey.volumeNameKey.rawValue)
        }
        guard let total = values.volumeTotalCapacity else {
            throw VolumeCapacityError.valueUnavailable(URLResourceKey.volumeTotalCapacityKey.rawValue)
        }
        guard let available = values.volumeAvailableCapacity else {
            throw VolumeCapacityError.valueUnavailable(URLResourceKey.volumeAvailableCapacityKey.rawValue)
        }

        return VolumeCapacity(
            volumeName: name,
            total: Int64(total),
            available: Int64(available),
            // Left nil when absent: substituting `available` would misreport
            // volumes that have purgeable space but do not expose this value.
            availableForImportantUsage: values.volumeAvailableCapacityForImportantUsage
        )
    }
}
