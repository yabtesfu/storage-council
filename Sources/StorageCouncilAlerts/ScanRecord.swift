import Foundation

/// The totals of one finished scan.
public struct ScanRecord: Sendable, Equatable, Codable {
    public struct Totals: Sendable, Equatable, Codable {
        public let fileCount: Int
        public let logicalSize: Int64
        public let allocatedSize: Int64

        public init(fileCount: Int, logicalSize: Int64, allocatedSize: Int64) {
            self.fileCount = fileCount
            self.logicalSize = logicalSize
            self.allocatedSize = allocatedSize
        }
    }

    public let date: Date
    public let totals: Totals
    /// Keyed by the category's raw value. Keys this version does not know are kept.
    public let categories: [String: Totals]

    public init(date: Date, totals: Totals, categories: [String: Totals]) {
        self.date = date
        self.totals = totals
        self.categories = categories
    }
}
