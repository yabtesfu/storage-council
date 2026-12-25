import Foundation
import Synchronization
import StorageCouncilAlerts
@testable import StorageCouncilUI

/// Records posts instead of showing them. Never asks macOS for permission.
final class FakeNotificationPoster: NotificationPoster {
    struct Post: Equatable {
        let identifier: String
        let title: String
        let body: String
    }

    private let grants: Bool
    private let failure: Mutex<(any Error)?>
    private let requestFailure: (any Error)?
    private let delay: Duration?
    private let recorded = Mutex<[Post]>([])
    private let attempts = Mutex(0)
    private let current: Mutex<NotificationAuthorization>

    /// `delay` holds each post that long before it is recorded, so a test
    /// can run another check while a post is in flight.
    init(grants: Bool = true, status: NotificationAuthorization = .notDetermined, failure: (any Error)? = nil,
         requestFailure: (any Error)? = nil, delay: Duration? = nil) {
        self.grants = grants
        self.failure = Mutex(failure)
        self.requestFailure = requestFailure
        self.delay = delay
        current = Mutex(status)
    }

    var posts: [Post] { recorded.withLock { $0 } }
    /// Posts started, including failed ones and ones still in flight.
    var postAttempts: Int { attempts.withLock { $0 } }

    func setFailure(_ error: (any Error)?) { failure.withLock { $0 = error } }

    func setAuthorization(_ status: NotificationAuthorization) {
        current.withLock { $0 = status }
    }

    func authorization() async -> NotificationAuthorization { current.withLock { $0 } }

    func requestAuthorization() async throws -> Bool {
        if let requestFailure { throw requestFailure }
        current.withLock { $0 = grants ? .allowed : .denied }
        return grants
    }

    func post(identifier: String, title: String, body: String) async throws {
        attempts.withLock { $0 += 1 }
        if let delay { try await Task.sleep(for: delay) }
        if let failure = failure.withLock({ $0 }) { throw failure }
        recorded.withLock { $0.append(Post(identifier: identifier, title: title, body: body)) }
    }
}

final class InMemoryAlertPreferences: AlertPreferencesStore {
    private let stored: Mutex<AlertPreferences>

    init(_ preferences: AlertPreferences = AlertPreferences()) {
        stored = Mutex(preferences)
    }

    var saved: AlertPreferences { stored.withLock { $0 } }

    func load() -> AlertPreferences { saved }
    func save(_ preferences: AlertPreferences) { stored.withLock { $0 = preferences } }
}

/// Hands out free space readings that a test sets between checks.
final class FakeCapacity: Sendable {
    private let next = Mutex<Result<CapacitySample, ReadFailure>>(.failure(ReadFailure()))
    private let count = Mutex(0)

    struct ReadFailure: Error, LocalizedError {
        var errorDescription: String? { "The volume did not answer." }
    }

    var reads: Int { count.withLock { $0 } }

    func set(availableGB: Double?) {
        let sample = CapacitySample(
            volumeName: "Macintosh HD", totalBytes: 1_000_000_000_000,
            availableBytes: availableGB.map { Int64($0 * 1_000_000_000) }, date: .now)
        next.withLock { $0 = .success(sample) }
    }

    func fail() {
        next.withLock { $0 = .failure(ReadFailure()) }
    }

    func read() throws -> CapacitySample {
        count.withLock { $0 += 1 }
        return try next.withLock { try $0.get() }
    }
}

final class FakeLoginItem: LoginItemService {
    private let current: Mutex<LoginItemStatus>
    private let failure: (any Error)?

    init(_ status: LoginItemStatus = .notRegistered, failure: (any Error)? = nil) {
        current = Mutex(status)
        self.failure = failure
    }

    var status: LoginItemStatus { current.withLock { $0 } }

    /// Stands in for the user changing the switch in System Settings.
    func setStatus(_ status: LoginItemStatus) { current.withLock { $0 = status } }

    func register() throws {
        if let failure { throw failure }
        current.withLock { $0 = .enabled }
    }

    func unregister() throws {
        if let failure { throw failure }
        current.withLock { $0 = .notRegistered }
    }
}
