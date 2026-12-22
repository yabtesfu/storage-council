import Foundation
import StorageCouncilCore

func formatted(_ bytes: Int64) -> String {
    bytes.formatted(.byteCount(style: .file))
}

func column(_ text: String, width: Int = 10) -> String {
    text.count >= width ? text : String(repeating: " ", count: width - text.count) + text
}

func printError(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

func reportVolumeCapacity() {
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
        printError("Could not read volume capacity: \(error.localizedDescription)")
        exit(1)
    }
}

func scanAndReport(_ root: URL, parallelism: Int) async {
    let result: ScanResult
    let clock = ContinuousClock()
    let start = clock.now
    // A progress line rewritten in place is only useful on a terminal; in a
    // pipe or file it would leave carriage returns in the output.
    let showProgress = isatty(STDERR_FILENO) == 1
    do {
        let scanner = DirectoryScanner(largestFileLimit: 10, parallelism: parallelism)
        result = try await scanner.scan(root) { progress in
            guard showProgress else { return }
            let line = "Scanning: \(progress.filesFound) files, \(formatted(progress.allocatedSizeFound)), \(progress.directoriesScanned) folders"
            FileHandle.standardError.write(Data("\r\u{1B}[K\(line)".utf8))
        }
        if showProgress {
            FileHandle.standardError.write(Data("\r\u{1B}[K".utf8))
        }
    } catch {
        printError("Could not scan \(root.path): \(error.localizedDescription)")
        exit(1)
    }
    let elapsed = clock.now - start

    print("Scanned: \(result.root.path)")
    print("Files: \(result.totalFileCount)  Folders: \(result.directories.count)  Time: \(elapsed)")
    print("Size: \(formatted(result.totalLogicalSize))  On disk: \(formatted(result.totalAllocatedSize)) (\(result.totalAllocatedSize) bytes)")
    print("Skipped: \(result.hardLinkDuplicatesSkipped) duplicate hard links, \(result.symbolicLinksSkipped) symbolic links, \(result.mountPointsSkipped) other volumes")

    let topFolders = result.directories.indices
        .filter { result.directories[$0].parentIndex == 0 }
        .sorted { result.directories[$0].allocatedSize > result.directories[$1].allocatedSize }
        .prefix(10)
    if !topFolders.isEmpty {
        print("\nLargest folders (on disk):")
        for index in topFolders {
            print("  \(column(formatted(result.directories[index].allocatedSize)))  \(result.directories[index].name)")
        }
    }

    if !result.largestFiles.isEmpty {
        print("\nLargest files (on disk):")
        for file in result.largestFiles {
            print("  \(column(formatted(file.allocatedSize)))  \(file.url.path)")
        }
    }

    if !result.issues.isEmpty {
        print("\nNot measured: \(result.issues.count) items")
        for issue in result.issues.prefix(10) {
            print("  \(issue.kind)  \(issue.url.path)")
        }
    }
}

print("council-scan \(CoreInfo.version)")

let usage = "usage: council-scan [--jobs N] [directory]"
var arguments = Array(CommandLine.arguments.dropFirst())
var parallelism = DirectoryScanner().parallelism
if let flag = arguments.firstIndex(of: "--jobs") {
    guard flag + 1 < arguments.count, let jobs = Int(arguments[flag + 1]), jobs > 0 else {
        printError(usage)
        exit(64)
    }
    parallelism = jobs
    arguments.removeSubrange(flag...(flag + 1))
}

switch arguments.count {
case 0:
    reportVolumeCapacity()
case 1:
    await scanAndReport(URL(fileURLWithPath: arguments[0], isDirectory: true), parallelism: parallelism)
default:
    printError(usage)
    exit(64)
}
