import Foundation

/// Reads a path the ways a file system could: as spelled, with `.` and `..`
/// applied to the text, and with every symbolic link followed on the way.
/// The privacy filter treats a path as private when any reading matches.
enum PathResolution {
    /// The components of an absolute path. A relative path, an empty one and
    /// one containing a NUL byte give `nil`.
    ///
    /// The split works on bytes. Splitting on characters would fuse a combining
    /// mark that follows a slash into the slash, hiding the component boundary.
    static func components(of path: String) -> [String]? {
        guard path.utf8.first == UInt8(ascii: "/"), !path.utf8.contains(0) else { return nil }
        return split(path)
    }

    static func split(_ path: String) -> [String] {
        path.utf8
            .split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: true)
            .map { String(decoding: $0, as: UTF8.self) }
    }

    /// `.` and `..` applied to the text alone. A `..` after a link component
    /// is wrong physically, which is why `physical` exists as well.
    static func lexical(_ components: [String]) -> [String] {
        var result: [String] = []
        for component in components {
            switch component {
            case ".": continue
            case "..": _ = result.popLast()
            default: result.append(component)
            }
        }
        return result
    }

    /// Firmlinks show the same folders at `/` and at `/System/Volumes/Data`.
    static func withoutDataVolume(_ components: [String]) -> [String] {
        let dataVolume = ["system", "volumes", "data"]
        guard components.count >= dataVolume.count,
              zip(components, dataVolume).allSatisfy({ folded($0) == $1 })
        else { return components }
        return Array(components.dropFirst(dataVolume.count))
    }

    /// Case and Unicode normalization differences do not make another folder
    /// on a default APFS volume. Folding errs toward matching, which only
    /// ever withholds more.
    static func folded(_ component: String) -> String {
        component.folding(options: [.caseInsensitive], locale: nil).decomposedStringWithCanonicalMapping
    }

    private enum LinkLookup {
        case notALink
        case target(String)
        case unreadable
    }

    private static func linkTarget(atPath path: String) -> LinkLookup {
        var buffer = [UInt8](repeating: 0, count: Int(PATH_MAX) + 1)
        let count = buffer.withUnsafeMutableBytes { bytes in
            readlink(path, bytes.baseAddress?.assumingMemoryBound(to: CChar.self), bytes.count - 1)
        }
        if count >= 0 {
            // A target that is not valid UTF-8 would be rebuilt with replacement
            // characters and could name a different place than the link does.
            guard let target = String(validating: buffer[0..<count], as: UTF8.self) else { return .unreadable }
            return .target(target)
        }
        switch errno {
        case ENOENT, ENOTDIR, EINVAL: return .notALink
        default: return .unreadable
        }
    }

    private static let maximumLinkHops = 40

    /// The components with every symbolic link replaced by its target and every
    /// `..` applied to the real parent. Components that do not exist are kept
    /// as they are, so the result is defined for items that have been removed
    /// since the scan, and a dangling link is still followed.
    ///
    /// `nil` when a component cannot be inspected or the links loop. The caller
    /// must then treat the path as unverifiable.
    static func physical(_ components: [String]) -> [String]? {
        var pending = Array(components.reversed())
        var current: [String] = []
        var hops = 0
        while let name = pending.popLast() {
            switch name {
            case ".":
                continue
            case "..":
                _ = current.popLast()
                continue
            default:
                break
            }
            let candidate = current + [name]
            switch linkTarget(atPath: "/" + candidate.joined(separator: "/")) {
            case .notALink:
                current = candidate
            case .unreadable:
                return nil
            case .target(let target):
                hops += 1
                if hops > maximumLinkHops { return nil }
                if target.hasPrefix("/") { current = [] }
                pending.append(contentsOf: split(target).reversed())
            }
        }
        return current
    }

    /// The location as given and with its links resolved, both without the
    /// Data volume prefix and without repeats.
    static func forms(of url: URL) -> [[String]] {
        guard let raw = components(of: url.path(percentEncoded: false)) else { return [] }
        let lexical = withoutDataVolume(lexical(raw))
        guard let physical = physical(raw).map(withoutDataVolume),
              physical != lexical
        else { return [lexical] }
        return [lexical, physical]
    }
}
