import Foundation
@testable import StorageCouncilAdvisor

/// A key that is obviously fake and unique, so a leak is found by searching for it.
enum Sentinel {
    static let keyText = "sk-SENTINEL-4f9c1e7a2b8d"
    static var key: APIKey { APIKey(keyText)! }
}

/// Records every request and answers with a scripted result. It opens no connection.
final class FakeTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [HTTPRequest] = []
    private let result: Result<HTTPResponse, TransportFailure>

    init(_ result: Result<HTTPResponse, TransportFailure>) { self.result = result }

    convenience init(status: Int, body: String) {
        self.init(.success(HTTPResponse(status: status, body: Data(body.utf8))))
    }

    var requests: [HTTPRequest] { lock.withLock { recorded } }

    func send(_ request: HTTPRequest) async throws(TransportFailure) -> HTTPResponse {
        lock.withLock { recorded.append(request) }
        return try result.get()
    }
}

/// Keys held in memory. The real Keychain is never touched by a test.
final class FakeKeyStore: APIKeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [ProviderID: APIKey]
    private let failure: KeyStoreError?

    init(keys: [ProviderID: APIKey] = [:], failure: KeyStoreError? = nil) {
        self.keys = keys
        self.failure = failure
    }

    func key(for provider: ProviderID) throws(KeyStoreError) -> APIKey? {
        if let failure { throw failure }
        return lock.withLock { keys[provider] }
    }

    func save(_ key: APIKey, for provider: ProviderID) throws(KeyStoreError) {
        if let failure { throw failure }
        lock.withLock { keys[provider] = key }
    }

    func deleteKey(for provider: ProviderID) throws(KeyStoreError) {
        if let failure { throw failure }
        lock.withLock { keys[provider] = nil }
    }
}

final class RecordingLogger: AdvisorLogger, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [AdvisorLogEvent] = []
    var events: [AdvisorLogEvent] { lock.withLock { recorded } }
    /// Everything the logger saw, as text, for searching.
    var text: String { events.map { "\($0) \(String(reflecting: $0))" }.joined(separator: "\n") }
    func log(_ event: AdvisorLogEvent) { lock.withLock { recorded.append(event) } }
}

struct FakeRunningApps: RunningAppChecker {
    let running: Set<String>
    func isRunning(bundleIdentifier: String) -> Bool { running.contains(bundleIdentifier) }
}

/// Builds prepared requests from paths that need no folder on disk.
enum Requests {
    /// Paths are spelled outside any private folder of the real machine, in a
    /// home that does not exist, so no private rule applies to them.
    static let home = URL(filePath: "/private/tmp/advisor-tests-nohome/casey", directoryHint: .isDirectory)

    static func item(_ path: String, kind: ItemKind = .folder, size: Int64 = 1_000) -> AdvisorItem {
        AdvisorItem(path: path, kind: kind, sizeBytes: size, categoryName: "CATEGORY-SENTINEL")
    }

    static func prepare(
        _ paths: [String], provider: ProviderID = .anthropic, model: String = "test-model"
    ) throws -> PreparedRequest {
        let preparer = RequestPreparer(
            home: home, usersFolder: URL(filePath: "/private/tmp/advisor-tests-nohome", directoryHint: .isDirectory),
            systemPrivateFolders: [], accountNames: [], dates: NoDates())
        return try preparer.prepare(items: paths.map { item($0) }, provider: provider, model: model)
    }
}

/// A well formed answer for `rows` rows.
func answerJSON(rows: Int, risk: String = "medium", confidence: String = "high") -> String {
    let entries = (0..<rows).map {
        #"{"id": \#($0), "risk": "\#(risk)", "reason": "Reason \#($0).", "confidence": "\#(confidence)"}"#
    }
    return "[" + entries.joined(separator: ", ") + "]"
}
