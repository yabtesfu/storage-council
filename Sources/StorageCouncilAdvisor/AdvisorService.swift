import Foundation

public enum AdvisorLogEvent: Equatable, Sendable, CustomStringConvertible {
    case sending(ProviderID, model: String, rows: Int)
    case received(ProviderID, status: Int)
    case failed(AdvisorError)

    public var description: String {
        switch self {
        case .sending(let provider, let model, let rows): "sending \(rows) rows to \(provider.displayName) (\(model))"
        case .received(let provider, let status): "\(provider.displayName) replied with status \(status)"
        case .failed(let error): "failed: \(error)"
        }
    }
}

/// Receives events that hold no key, header, body or reply text.
public protocol AdvisorLogger: Sendable {
    func log(_ event: AdvisorLogEvent)
}

public struct NoAdvisorLogger: AdvisorLogger {
    public init() {}
    public func log(_ event: AdvisorLogEvent) {}
}

/// Sends a prepared request and reads the answer.
///
/// It takes only a `PreparedRequest` and transmits the body its provider client
/// builds from that request alone. The caller must have shown the user that
/// request and received their confirmation; the type cannot check it.
public struct AdvisorService: Sendable {
    private let transport: any HTTPTransport
    private let keyStore: any APIKeyStore
    private let logger: any AdvisorLogger
    private let clients: [ProviderID: any ProviderClient]
    private let now: @Sendable () -> Date

    public init(
        transport: any HTTPTransport,
        keyStore: any APIKeyStore,
        logger: any AdvisorLogger = NoAdvisorLogger(),
        clients: [any ProviderClient] = [AnthropicClient(), OpenAIClient()],
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.transport = transport
        self.keyStore = keyStore
        self.logger = logger
        self.clients = Dictionary(clients.map { ($0.provider, $0) }, uniquingKeysWith: { _, later in later })
        self.now = now
    }

    /// One verdict per row of the request, in row order.
    public func send(_ request: PreparedRequest) async throws(AdvisorError) -> [Verdict] {
        do {
            return try await perform(request)
        } catch {
            logger.log(.failed(error))
            throw error
        }
    }

    private func perform(_ request: PreparedRequest) async throws(AdvisorError) -> [Verdict] {
        guard !request.isEmpty else { throw .emptyRequest }
        guard let client = clients[request.provider] else { throw .transportFailed }

        let stored: APIKey?
        do {
            stored = try keyStore.key(for: request.provider)
        } catch {
            throw .keyStoreFailed(error)
        }
        guard let key = stored else { throw .missingAPIKey(request.provider) }

        let http = try client.httpRequest(for: request, key: key)
        logger.log(.sending(request.provider, model: request.model, rows: request.rows.count))

        let response: HTTPResponse
        do {
            response = try await transport.send(http)
        } catch {
            switch error {
            case .offline: throw .offline
            case .timedOut: throw .timedOut
            case .cancelled: throw .cancelled
            case .other: throw .transportFailed
            }
        }
        logger.log(.received(request.provider, status: response.status))

        let text: String
        do {
            text = try client.answerText(from: response)
        } catch {
            throw Self.withoutKey(error, key)
        }
        return try AnswerParser.parse(text, for: request, date: now())
    }

    /// An error type from a provider passes the character allow list even when
    /// the provider echoed the key into it. The one place that holds both the
    /// error and the key drops the type in that case.
    private static func withoutKey(_ error: AdvisorError, _ key: APIKey) -> AdvisorError {
        guard case .http(let provider, let status, let type?) = error else { return error }
        let echoed = key.withValue { value in type.contains(value) || value.contains(type) }
        return echoed ? .http(provider, status: status, errorType: nil) : error
    }
}
