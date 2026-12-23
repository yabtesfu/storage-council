import Foundation

/// Free space on a volume at one moment, in bytes.
public struct CapacityReading: Sendable, Equatable {
    public let totalBytes: Int64
    /// The figure Finder shows, which counts purgeable space
    /// (`volumeAvailableCapacityForImportantUsage`). When the volume does not
    /// report it, pass no reading rather than the raw free space, so that a
    /// change of figure cannot trigger a notification.
    public let availableBytes: Int64
    public let date: Date

    public init(totalBytes: Int64, availableBytes: Int64, date: Date) {
        self.totalBytes = totalBytes
        self.availableBytes = availableBytes
        self.date = date
    }

    var isPlausible: Bool {
        totalBytes > 0 && availableBytes >= 0 && availableBytes <= totalBytes
    }
}
