import Foundation
import Observation
import StorageCouncilCore

/// The window's state: the volume's capacity and the latest scan.
@MainActor
@Observable
public final class ScanModel {
    public enum Phase: Equatable {
        case idle
        case scanning
        case finished
        case cancelled
        case failed(String)
    }

    public private(set) var phase: Phase = .idle
    /// The latest report of a running scan; `nil` before the first report.
    public private(set) var progress: ScanProgress?
    /// The last completed scan. A cancelled or failed scan leaves the previous
    /// result in place.
    public private(set) var result: ScanResult?
    public private(set) var capacity: VolumeCapacity?
    public private(set) var capacityError: String?
    public var selectedCategory: FileCategory? {
        didSet { if selectedCategory != oldValue { selectedItems = [] } }
    }
    /// Rows selected in the detail table, by URL. Cleared when the category changes.
    public var selectedItems: Set<URL> = []

    public let root: URL
    private let scanner: DirectoryScanner
    private(set) var scanTask: Task<Void, Never>?

    /// The default root is the Data volume, which holds every user file. A
    /// scan of `/` would reach the same files through firmlinks.
    public init(
        root: URL = URL(fileURLWithPath: "/System/Volumes/Data", isDirectory: true),
        scanner: DirectoryScanner = DirectoryScanner()
    ) {
        self.root = root
        self.scanner = scanner
    }

    public var isScanning: Bool { phase == .scanning }

    /// Categories of the last result, largest first, with Other last because
    /// it holds what the rules could not sort. Empty categories are left out.
    public var categoryRows: [CategoryRow] {
        result.map(CategoryRow.rows(for:)) ?? []
    }

    /// Unmeasured items of the last result, grouped by what the user can do
    /// about them.
    public var unmeasured: UnmeasuredCounts {
        UnmeasuredCounts(result?.issues ?? [])
    }

    public func refreshCapacity() {
        do {
            capacity = try VolumeCapacity.read(containing: root)
            capacityError = nil
        } catch {
            capacityError = error.localizedDescription
        }
    }

    /// Starts a scan unless one is running.
    public func startScan() {
        guard !isScanning else { return }
        // Set before the task runs, so a second call in the same main actor
        // turn sees the scan and cannot start another one.
        phase = .scanning
        scanTask = Task { await scan() }
    }

    public func cancelScan() {
        scanTask?.cancel()
    }

    /// Runs one scan to completion, cancellation or failure. Callers outside
    /// tests go through `startScan`, which prevents overlapping scans.
    func scan() async {
        phase = .scanning
        progress = nil
        refreshCapacity()

        // Progress arrives on the scanner's executor. Only the newest report
        // matters, so older ones are dropped while the main actor is busy.
        let (reports, continuation) = AsyncStream.makeStream(of: ScanProgress.self, bufferingPolicy: .bufferingNewest(1))
        let progressUpdates = Task {
            for await report in reports {
                progress = report
            }
        }

        let outcome: Result<ScanResult, any Error>
        do {
            outcome = .success(try await scanner.scan(root) { continuation.yield($0) })
        } catch {
            outcome = .failure(error)
        }
        // Drain the stream on every path, so no report from this scan can
        // land after its phase changes or after the next scan starts.
        continuation.finish()
        await progressUpdates.value

        switch outcome {
        case .success(let scanned):
            result = scanned
            // Keep the selection across scans while that category still has files.
            if selectedCategory.flatMap({ scanned.categories[$0] }) == nil {
                selectedCategory = CategoryRow.rows(for: scanned).first?.category
            }
            // Drop selected rows the new result no longer lists, so Show in
            // Finder never receives a path that is gone.
            let listed = Set((selectedCategory.flatMap { scanned.largestItems[$0] } ?? []).map(\.url))
            selectedItems.formIntersection(listed)
            phase = .finished
        case .failure(is CancellationError):
            phase = .cancelled
        case .failure(let error):
            phase = .failed(error.localizedDescription)
        }
        refreshCapacity()
    }
}

/// Items a scan could not measure, grouped by what the user can do about them.
public struct UnmeasuredCounts: Equatable, Sendable {
    /// Items macOS refused to read (`EPERM`): privacy settings, which Full
    /// Disk Access lifts, or System Integrity Protection, which Full Disk
    /// Access does not lift. The error does not say which.
    public var protectedByMacOS = 0
    /// Items denied by Unix permissions, that vanished, or that failed to read.
    public var unreadable = 0
    /// Cloud placeholder folders, skipped because listing them would download them.
    public var cloudOnly = 0

    init(protectedByMacOS: Int, unreadable: Int, cloudOnly: Int) {
        self.protectedByMacOS = protectedByMacOS
        self.unreadable = unreadable
        self.cloudOnly = cloudOnly
    }

    public init(_ issues: [ScanIssue]) {
        for issue in issues {
            switch issue.kind {
            case .notPermitted: protectedByMacOS += 1
            case .skippedDataless: cloudOnly += 1
            case .accessDenied, .vanished, .other: unreadable += 1
            }
        }
    }

    public var isEmpty: Bool {
        protectedByMacOS == 0 && unreadable == 0 && cloudOnly == 0
    }
}

public enum FullDiskAccess {
    /// The Full Disk Access list in System Settings > Privacy & Security.
    /// Opening it changes nothing; the user turns access on there. Apple
    /// documents no URL for this pane: the string relies on the legacy pane ID
    /// and the `Privacy_AllFiles` anchor, which System Settings declares in
    /// SecurityPrivacyExtension.appex (verified on macOS 27.3). Check them
    /// there after an OS update.
    public static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!
}

/// One category's line in the sidebar.
public struct CategoryRow: Identifiable, Equatable, Sendable {
    public let category: FileCategory
    public let size: SizeTotal
    /// Share of the scanned total on disk, from 0 to 1.
    public let share: Double

    public var id: FileCategory { category }

    public static func rows(for result: ScanResult) -> [CategoryRow] {
        let total = Double(max(result.totalAllocatedSize, 1))
        return result.categories
            .filter { $0.value.fileCount > 0 }
            .sorted { lhs, rhs in
                if (lhs.key == .other) != (rhs.key == .other) { return rhs.key == .other }
                if lhs.value.allocatedSize != rhs.value.allocatedSize { return lhs.value.allocatedSize > rhs.value.allocatedSize }
                return lhs.key.title < rhs.key.title
            }
            .map { CategoryRow(category: $0.key, size: $0.value, share: Double($0.value.allocatedSize) / total) }
    }
}
