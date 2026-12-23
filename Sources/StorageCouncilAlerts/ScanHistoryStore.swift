import Foundation

public enum ScanHistoryError: Error, Equatable {
    /// The history file exists but cannot be decoded.
    case damaged
    /// The file declares a newer format. It is never overwritten.
    case unsupportedVersion(Int)
    /// A symbolic link, folder or special file is where the history file belongs.
    case notARegularFile
}

/// Scan history in one JSON file inside a folder chosen by the caller.
///
/// Use one store per folder: separate instances writing at once can lose records.
public actor ScanHistoryStore {
    /// Records this much older than the one being appended are dropped.
    public static let retention: TimeInterval = 365 * 86_400

    private static let version = 1

    private struct Header: Decodable {
        let version: Int
    }

    private struct Contents: Codable {
        let version: Int
        let records: [ScanRecord]
    }

    private let folder: URL
    private let file: URL

    public init(folder: URL) {
        self.folder = folder
        self.file = folder.appending(path: "scan-history.json", directoryHint: .notDirectory)
    }

    /// Records from oldest to newest, or an empty array when none were saved.
    /// Expired records stay until the next `append`. A scan taken while the
    /// system clock was ahead is kept, so the last record can be dated in the
    /// future.
    ///
    /// - Throws: `ScanHistoryError`, or the Cocoa error when the file cannot be read.
    public func load() throws -> [ScanRecord] {
        guard try fileExists() else { return [] }
        let data = try Data(contentsOf: file)
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(Header.self, from: data) else {
            throw ScanHistoryError.damaged
        }
        guard header.version >= Self.version else { throw ScanHistoryError.damaged }
        guard header.version == Self.version else {
            throw ScanHistoryError.unsupportedVersion(header.version)
        }
        guard let contents = try? decoder.decode(Contents.self, from: data) else {
            throw ScanHistoryError.damaged
        }
        return contents.records.sorted { $0.date < $1.date }
    }

    /// Adds a record and drops those past the retention period.
    ///
    /// Nothing is dropped when the record is more than the retention period
    /// newer than every saved one. A wrong system clock looks the same as a
    /// long gap between scans, so expiry waits for the following record. A
    /// second scan under the same wrong clock therefore drops the older history.
    ///
    /// - Returns: The copy kept of a damaged history file, inside the same
    ///   folder, or `nil` when the file was not damaged.
    @discardableResult
    public func append(_ record: ScanRecord) throws -> URL? {
        var records: [ScanRecord] = []
        var isDamaged = false
        do {
            records = try load()
        } catch ScanHistoryError.damaged {
            isDamaged = true
        }

        let previousNewest = records.last?.date
        records.append(record)
        records.sort { $0.date < $1.date }
        let followsLongGap = previousNewest.map { record.date.timeIntervalSince($0) > Self.retention }
        if followsLongGap != true {
            records.removeAll { record.date.timeIntervalSince($0.date) > Self.retention }
        }
        let data = try JSONEncoder().encode(Contents(version: Self.version, records: records))

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Copied, not moved, so a failed write leaves the damaged file in place
        // and the next append reports it again.
        var copy: URL?
        if isDamaged {
            let destination = folder.appending(
                path: "scan-history.damaged-\(UUID().uuidString).json",
                directoryHint: .notDirectory
            )
            try FileManager.default.copyItem(at: file, to: destination)
            copy = destination
        }
        try data.write(to: file, options: .atomic)
        return copy
    }

    /// Checks the entry itself, without following a symbolic link.
    private func fileExists() throws -> Bool {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else {
                throw ScanHistoryError.notARegularFile
            }
            return true
        } catch CocoaError.fileReadNoSuchFile {
            return false
        }
    }
}
