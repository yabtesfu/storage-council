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

func scanAndReport(_ root: URL, parallelism: Int, excluding excludedDirectories: [URL]) async {
    let result: ScanResult
    let clock = ContinuousClock()
    let start = clock.now
    // A progress line rewritten in place is only useful on a terminal; in a
    // pipe or file it would leave carriage returns in the output.
    let showProgress = isatty(STDERR_FILENO) == 1
    do {
        let scanner = DirectoryScanner(
            largestFileLimit: 10,
            excludedDirectories: excludedDirectories,
            parallelism: parallelism
        )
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
    print("Skipped: \(result.hardLinkDuplicatesSkipped) duplicate hard links, \(result.symbolicLinksSkipped) symbolic links, \(result.mountPointsSkipped) other volumes, \(result.excludedDirectories.count) excluded folders")
    for excluded in result.excludedDirectories {
        print("  excluded: \(excluded.path)")
    }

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

    // Largest first, with Other last because it is what the rules could not sort.
    let categories = result.categories
        .filter { $0.value.fileCount > 0 }
        .sorted { ($0.key == .other ? 1 : 0, -$0.value.allocatedSize) < ($1.key == .other ? 1 : 0, -$1.value.allocatedSize) }
    if !categories.isEmpty {
        let total = max(result.totalAllocatedSize, 1)
        print("\nBy type (on disk):")
        for (category, size) in categories {
            let share = (Double(size.allocatedSize) / Double(total)).formatted(.percent.precision(.fractionLength(1)))
            print("  \(column(formatted(size.allocatedSize)))  \(column(share, width: 6))  \(category.title) (\(size.fileCount) \(size.fileCount == 1 ? "file" : "files"))")
            for item in (result.largestItems[category] ?? []).prefix(3) {
                let suffix = item.kind == .folder ? "/" : ""
                print("  \(column("", width: 20))\(column(formatted(item.size.allocatedSize)))  \(item.url.path)\(suffix)")
            }
        }
    }

    if !result.largestFiles.isEmpty {
        print("\nLargest files (on disk):")
        for file in result.largestFiles {
            print("  \(column(formatted(file.allocatedSize)))  \(file.url.path)  [\(file.category.title)]")
        }
    }

    if !result.issues.isEmpty {
        let countsByKind = Dictionary(grouping: result.issues, by: { "\($0.kind)" }).mapValues(\.count)
        let summary = countsByKind.sorted { $0.value > $1.value }.map { "\($0.key): \($0.value)" }.joined(separator: ", ")
        print("\nNot measured: \(result.issues.count) items (\(summary))")
        for issue in result.issues.prefix(10) {
            print("  \(issue.kind)  \(issue.url.path)")
        }
        if result.issues.count > 10 {
            print("  ... and \(result.issues.count - 10) more")
        }
    }
}

print("council-scan \(CoreInfo.version)")

let usage = "usage: council-scan [--jobs N] [--exclude DIRECTORY]... [directory]"
var parallelism = DirectoryScanner().parallelism
var excludedDirectories: [URL] = []
var positional: [String] = []

var remaining = CommandLine.arguments.dropFirst()[...]
while let argument = remaining.popFirst() {
    switch argument {
    case "--jobs":
        guard let value = remaining.popFirst(), let jobs = Int(value), jobs > 0 else {
            printError(usage)
            exit(64)
        }
        parallelism = jobs
    case "--exclude":
        guard let value = remaining.popFirst() else {
            printError(usage)
            exit(64)
        }
        excludedDirectories.append(URL(fileURLWithPath: value, isDirectory: true))
    default:
        positional.append(argument)
    }
}

switch positional.count {
case 0:
    reportVolumeCapacity()
case 1:
    await scanAndReport(
        URL(fileURLWithPath: positional[0], isDirectory: true),
        parallelism: parallelism,
        excluding: excludedDirectories
    )
default:
    printError(usage)
    exit(64)
}
