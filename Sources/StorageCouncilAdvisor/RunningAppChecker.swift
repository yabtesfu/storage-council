import Foundation

/// Whether an app is running right now. The app fills this from `NSWorkspace`;
/// the module has no AppKit dependency and tests use a fake.
public protocol RunningAppChecker: Sendable {
    func isRunning(bundleIdentifier: String) -> Bool
}

public struct NoRunningApps: RunningAppChecker {
    public init() {}
    public func isRunning(bundleIdentifier: String) -> Bool { false }
}
