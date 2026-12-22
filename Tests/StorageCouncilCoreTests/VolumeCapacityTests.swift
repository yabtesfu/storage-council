import Foundation
import Testing
@testable import StorageCouncilCore

// These tests read the live startup volume, so they assert invariants rather
// than exact values: free space changes between reads.
@Suite struct VolumeCapacityTests {
    @Test func reportsConsistentValuesForTheTemporaryDirectoryVolume() throws {
        let capacity = try VolumeCapacity.read(containing: FileManager.default.temporaryDirectory)

        #expect(!capacity.volumeName.isEmpty)
        #expect(capacity.total > 0)
        #expect(capacity.available >= 0)
        #expect(capacity.available <= capacity.total)
        if let important = capacity.availableForImportantUsage {
            #expect(important >= 0)
            #expect(important <= capacity.total)
        }
    }

    // `/` and the Data volume are separate APFS volumes in one container, joined
    // by firmlinks; both must report the same shared container capacity.
    @Test func reportsTheSameContainerForTheRootAndDataVolumes() throws {
        let root = try VolumeCapacity.read(containing: URL(fileURLWithPath: "/"))
        let data = try VolumeCapacity.read(containing: URL(fileURLWithPath: "/System/Volumes/Data"))

        #expect(root.total == data.total)
    }

    @Test func throwsForAPathThatDoesNotExist() {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)

        #expect(throws: (any Error).self) {
            try VolumeCapacity.read(containing: missing)
        }
    }
}
