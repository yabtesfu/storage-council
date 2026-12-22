import Foundation

/// Running totals reported while a scan is in progress. Sizes count only files
/// found so far; folder totals are not available until the scan finishes.
public struct ScanProgress: Sendable, Equatable {
    public let directoriesScanned: Int
    public let filesFound: Int
    public let allocatedSizeFound: Int64
    public let issueCount: Int
    /// The directory whose listing was merged most recently.
    public let currentDirectory: URL
}
