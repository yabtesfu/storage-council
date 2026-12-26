import Foundation

/// A request ready for the network. Its description lists header names only,
/// because header values include the API key.
public struct HTTPRequest: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let url: URL
    public let method: String
    public let headers: [String: String]
    public let body: Data
    public let timeout: TimeInterval

    /// Internal so that only the provider clients can make one. Their bodies
    /// come from a prepared request, or are empty.
    init(url: URL, method: String, headers: [String: String], body: Data, timeout: TimeInterval) {
        self.url = url
        self.method = method
        self.headers = headers
        self.body = body
        self.timeout = timeout
    }

    public var description: String {
        "\(method) \(url.host() ?? "?")\(url.path()) headers: \(headers.keys.sorted().joined(separator: ", ")) body: \(body.count) bytes"
    }
    public var debugDescription: String { description }
    /// Header values include the API key, so reflection shows the shape only.
    public var customMirror: Mirror { Mirror(self, children: ["description": description]) }
}

public struct HTTPResponse: Sendable {
    public let status: Int
    public let body: Data

    public init(status: Int, body: Data) {
        self.status = status
        self.body = body
    }
}

public enum TransportFailure: Error, Equatable, Sendable {
    case offline
    case timedOut
    case cancelled
    case other
}

/// The only way the advisor reaches the network. Production uses
/// `URLSessionTransport`; tests use a fake that records what it was given.
public protocol HTTPTransport: Sendable {
    func send(_ request: HTTPRequest) async throws(TransportFailure) -> HTTPResponse
}
