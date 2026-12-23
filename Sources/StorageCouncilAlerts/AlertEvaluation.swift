public enum AlertLevel: Int, Sendable, Codable, Comparable {
    case warning = 1
    case critical = 2

    public static func < (lhs: AlertLevel, rhs: AlertLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Free space limits. A level applies while free space is strictly below its
/// limit, and re-arms once free space reaches the limit plus the margin.
public struct AlertThresholds: Sendable, Equatable {
    public let warningBytes: Int64
    public let criticalBytes: Int64
    public let rearmMarginBytes: Int64

    /// 20 GB and 10 GB with a 2 GB margin, in decimal units as Finder shows them.
    public static let standard = AlertThresholds(
        uncheckedWarning: 20_000_000_000,
        critical: 10_000_000_000,
        margin: 2_000_000_000
    )

    /// Returns `nil` for negative values, a critical limit above the warning
    /// limit, or a margin that overflows.
    public init?(warningBytes: Int64, criticalBytes: Int64, rearmMarginBytes: Int64) {
        guard criticalBytes >= 0, warningBytes >= criticalBytes, rearmMarginBytes >= 0,
              !warningBytes.addingReportingOverflow(rearmMarginBytes).overflow
        else { return nil }
        self.init(uncheckedWarning: warningBytes, critical: criticalBytes, margin: rearmMarginBytes)
    }

    private init(uncheckedWarning: Int64, critical: Int64, margin: Int64) {
        warningBytes = uncheckedWarning
        criticalBytes = critical
        rearmMarginBytes = margin
    }

    func limit(for level: AlertLevel) -> Int64 {
        switch level {
        case .warning: warningBytes
        case .critical: criticalBytes
        }
    }
}

/// What has already been notified. The caller persists it between launches so
/// that a restart does not repeat a notification.
public struct AlertState: Sendable, Equatable, Codable {
    /// The most severe level notified and not yet cleared. Lower levels count
    /// as notified too.
    public var notified: AlertLevel?

    public init(notified: AlertLevel? = nil) {
        self.notified = notified
    }
}

public struct AlertDecision: Sendable, Equatable {
    public let state: AlertState
    /// The level to notify now, or `nil` to stay quiet.
    public let notification: AlertLevel?
}

/// Decides whether a reading deserves a notification. A missing or impossible
/// reading changes nothing.
public func evaluateAlert(
    reading: CapacityReading?,
    state: AlertState,
    thresholds: AlertThresholds = .standard
) -> AlertDecision {
    guard let reading, reading.isPlausible else {
        return AlertDecision(state: state, notification: nil)
    }
    let available = reading.availableBytes

    var notified = state.notified
    while let level = notified,
          available >= thresholds.limit(for: level) + thresholds.rearmMarginBytes {
        notified = AlertLevel(rawValue: level.rawValue - 1)
    }

    let current: AlertLevel? =
        if available < thresholds.criticalBytes {
            .critical
        } else if available < thresholds.warningBytes {
            .warning
        } else {
            nil
        }

    if let current, notified.map({ current > $0 }) ?? true {
        return AlertDecision(state: AlertState(notified: current), notification: current)
    }
    return AlertDecision(state: AlertState(notified: notified), notification: nil)
}
