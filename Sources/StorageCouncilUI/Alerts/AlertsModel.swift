import AppKit
import Foundation
import Observation
import StorageCouncilAlerts
import StorageCouncilCore
import UserNotifications

/// Free space on the watched volume at one moment.
public struct CapacitySample: Sendable, Equatable {
    let volumeName: String
    let totalBytes: Int64
    /// The figure Finder shows, or `nil` when the volume does not report it.
    let availableBytes: Int64?
    let date: Date

    init(volumeName: String, totalBytes: Int64, availableBytes: Int64?, date: Date) {
        self.volumeName = volumeName
        self.totalBytes = totalBytes
        self.availableBytes = availableBytes
        self.date = date
    }

    init(_ capacity: VolumeCapacity, date: Date) {
        self.init(volumeName: capacity.volumeName, totalBytes: capacity.total,
                  availableBytes: capacity.availableForImportantUsage, date: date)
    }

    /// No reading without Finder's figure: the engine must not compare the
    /// raw free space, which leaves out purgeable space, against its limits.
    var reading: CapacityReading? {
        availableBytes.map { CapacityReading(totalBytes: totalBytes, availableBytes: $0, date: date) }
    }
}

public enum NotificationAuthorization: Sendable, Equatable {
    case notDetermined
    case allowed
    case denied
}

/// Posts notifications. Tests use a fake, so no test asks macOS for permission.
public protocol NotificationPoster: Sendable {
    func authorization() async -> NotificationAuthorization
    /// Asks macOS for permission. macOS shows its prompt once; later calls
    /// return the user's earlier answer. Throws when macOS could not ask,
    /// which is not a refusal.
    func requestAuthorization() async throws -> Bool
    /// Posting again with the same identifier replaces the earlier notification.
    func post(identifier: String, title: String, body: String) async throws
}

public struct UserNotificationPoster: NotificationPoster {
    public init() {}

    public func authorization() async -> NotificationAuthorization {
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .notDetermined: .notDetermined
        case .denied: .denied
        default: .allowed
        }
    }

    public func requestAuthorization() async throws -> Bool {
        try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    public func post(identifier: String, title: String, body: String) async throws {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
    }
}

/// Whether to notify, and what has been notified, kept across launches so a
/// restart does not repeat a notification.
public struct AlertPreferences: Codable, Equatable, Sendable {
    var notifies = false
    var state = AlertState()
}

public protocol AlertPreferencesStore: Sendable {
    func load() -> AlertPreferences
    func save(_ preferences: AlertPreferences)
}

public struct UserDefaultsAlertPreferences: AlertPreferencesStore {
    private static let key = "alerts.preferences"

    public init() {}

    public func load() -> AlertPreferences {
        UserDefaults.standard.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode(AlertPreferences.self, from: $0) } ?? AlertPreferences()
    }

    public func save(_ preferences: AlertPreferences) {
        UserDefaults.standard.set(try? JSONEncoder().encode(preferences), forKey: Self.key)
    }
}

/// Reads free space on a schedule and posts a notification when it runs low.
///
/// Checks run while the app runs, in the window or the menu bar: every
/// `interval` and when the Mac wakes. There is no background helper.
@MainActor
@Observable
public final class AlertsModel {
    public private(set) var latest: CapacitySample?
    public private(set) var readFailure: String?
    public private(set) var notifies: Bool
    private(set) var authorization: NotificationAuthorization = .notDetermined
    private(set) var postFailure: String?
    /// Why macOS could not ask for permission, as opposed to the user refusing.
    private(set) var permissionFailure: String?
    private var state: AlertState

    private let reader: @Sendable () async throws -> CapacitySample
    private let poster: any NotificationPoster
    private let store: any AlertPreferencesStore
    let interval: Duration
    private var monitor: Task<Void, Never>?
    /// Counts reads, so a slower, older read cannot replace a newer one.
    private var reads = 0
    /// Set while macOS is asked for permission, so a second tap waits.
    private(set) var isRequesting = false
    private var wakeObserver: (any NSObjectProtocol)?

    static let notificationIdentifier = "low-space"

    public init(
        reader: @escaping @Sendable () async throws -> CapacitySample,
        poster: any NotificationPoster,
        store: any AlertPreferencesStore,
        interval: Duration = .seconds(15 * 60)
    ) {
        self.reader = reader
        self.poster = poster
        self.store = store
        self.interval = interval
        let preferences = store.load()
        notifies = preferences.notifies
        state = preferences.state
    }

    /// Watches the Data volume, which holds every user file, with the system's
    /// notifications and the app's user defaults.
    public static func production(
        volume: URL = URL(fileURLWithPath: "/System/Volumes/Data", isDirectory: true)
    ) -> AlertsModel {
        AlertsModel(reader: { try await readSample(volume) }, poster: UserNotificationPoster(), store: UserDefaultsAlertPreferences())
    }

    /// Runs off the main actor: Finder's figure comes from a system service
    /// and the call waits for its answer.
    @concurrent
    private nonisolated static func readSample(_ volume: URL) async throws -> CapacitySample {
        CapacitySample(try VolumeCapacity.read(containing: volume), date: .now)
    }

    /// Starts the schedule. Calling it again does nothing.
    public func start() {
        guard monitor == nil else { return }
        monitor = Task { [weak self, interval] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.check()
                try? await Task.sleep(for: interval)
            }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.check() }
        }
        Task { await refreshAuthorization() }
    }

    public func stop() {
        monitor?.cancel()
        monitor = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
    }

    var isRunning: Bool { monitor != nil }

    /// Reads free space and notifies if a limit was crossed.
    func check() async {
        reads += 1
        let read = reads
        let sample: CapacitySample
        do {
            sample = try await reader()
        } catch {
            if read == reads { readFailure = error.localizedDescription }
            return
        }
        guard read == reads else { return }
        latest = sample
        readFailure = nil
        // A post macOS would drop must not mark the condition as notified,
        // or it would stay silent once notifications are allowed again.
        // Checked after the await, which the switch may change.
        await refreshAuthorization()
        guard notifies, authorization != .denied, read == reads else { return }
        // Evaluated and stored before the post awaits, so a check that
        // overlaps this one sees the new state and cannot notify twice.
        let previous = state
        let decision = evaluateAlert(reading: sample.reading, state: state)
        state = decision.state
        save()
        guard let level = decision.notification, let available = sample.availableBytes else { return }
        let text = Self.notification(level, availableBytes: available, volumeName: sample.volumeName)
        do {
            try await poster.post(identifier: Self.notificationIdentifier, title: text.title, body: text.body)
            postFailure = nil
        } catch {
            postFailure = error.localizedDescription
            // Unmarked so the next check tries again, unless a newer check
            // or the switch has replaced the state in the meantime.
            if state == decision.state {
                state = previous
                save()
            }
        }
    }

    /// Turning notifications on asks macOS for permission first and starts
    /// from a clean state, so a limit already crossed is notified once right away.
    func setNotifies(_ isOn: Bool) async {
        guard !isRequesting else { return }
        guard isOn else {
            notifies = false
            save()
            return
        }
        isRequesting = true
        defer { isRequesting = false }
        let granted: Bool
        do {
            granted = try await poster.requestAuthorization()
            permissionFailure = nil
        } catch {
            permissionFailure = error.localizedDescription
            return
        }
        guard granted else {
            authorization = .denied
            return
        }
        authorization = .allowed
        notifies = true
        state = AlertState()
        save()
        await check()
    }

    /// Notices when the user turned notifications off in System Settings.
    func refreshAuthorization() async {
        authorization = await poster.authorization()
    }

    private func save() {
        store.save(AlertPreferences(notifies: notifies, state: state))
    }

    static func notification(_ level: AlertLevel, availableBytes: Int64, volumeName: String) -> (title: String, body: String) {
        let available = formatted(availableBytes)
        return switch level {
        case .warning:
            ("Disk space is low", "\(available) available on \(volumeName). Open Storage Council to see what uses the space.")
        case .critical:
            ("Disk space is very low", "Only \(available) available on \(volumeName). Apps may fail to save files. Open Storage Council to see what uses the space.")
        }
    }
}

/// Opens the main window when the user clicks a notification, and shows
/// notifications while the app is in front too.
public final class NotificationClickHandler: NSObject, UNUserNotificationCenterDelegate, Sendable {
    private let onOpen: @MainActor @Sendable () -> Void

    public init(onOpen: @escaping @MainActor @Sendable () -> Void) {
        self.onOpen = onOpen
    }

    public func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await onOpen()
    }

    public func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
