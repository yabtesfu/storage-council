import Foundation
import StorageCouncilCore

print("council-scan \(CoreInfo.version)")

func formatted(_ bytes: Int64) -> String {
    bytes.formatted(.byteCount(style: .file))
}

let dataVolume = URL(fileURLWithPath: "/System/Volumes/Data", isDirectory: true)

do {
    let capacity = try VolumeCapacity.read(containing: dataVolume)
    print("Volume: \(capacity.volumeName)")
    print("Total: \(formatted(capacity.total))")
    print("Available: \(formatted(capacity.available))")
    if let important = capacity.availableForImportantUsage {
        print("Available including purgeable space: \(formatted(important))")
    }
} catch {
    FileHandle.standardError.write(Data("Could not read volume capacity: \(error.localizedDescription)\n".utf8))
    exit(1)
}
