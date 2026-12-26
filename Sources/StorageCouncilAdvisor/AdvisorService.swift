import Foundation

public enum AdvisorLogEvent: Equatable, Sendable, CustomStringConvertible {
    case sending(ProviderID, model: String, rows: Int)
    case checkingKey(ProviderID, model: String)
    case received(ProviderID, status: Int)
    case failed(AdvisorError)

    public var description: String {
        switch self {
        case .sending(let provider, let model, let rows): "sending \(rows) rows to \(provider.displayName) (\(model))"
        case .checkingKey(let provider, let model): "checking the key for \(provider.displayName) (\(model))"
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

/// Sends a prepared request and reads the answer, and checks saved keys.
///
/// `send` takes only a `PreparedRequest` and transmits the body its provider
/// client builds from that request alone. The caller must have shown the user
/// that request and received their confirmation; the type cannot check it.
/// `checkKey` transmits nothing about any file.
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

    /// Asks the provider whether the saved key works with a model. It sends
    /// the key and the model's ID, and nothing else.
    public func checkKey(for provider: ProviderID, model: String) async throws(AdvisorError) -> KeyCheck {
        do {
            return try await performCheck(provider, model: model)
        } catch {
            logger.log(.failed(error))
            throw error
        }
    }

    private func performCheck(_ provider: ProviderID, model: String) async throws(AdvisorError) -> KeyCheck {
        guard let client = clients[provider] else { throw .transportFailed }
        let key = try savedKey(for: provider)
        guard let http = client.modelLookup(model, key: key) else { throw .invalidModel }
        logger.log(.checkingKey(provider, model: model))
        let response = try await transmit(http, to: provider)
        do {
            return try client.keyCheck(from: response)
        } catch {
            throw Self.withoutKey(error, key)
        }
    }

    private func perform(_ request: PreparedRequest) async throws(AdvisorError) -> [Verdict] {
        guard !request.isEmpty else { throw .emptyRequest }
        guard let client = clients[request.provider] else { throw .transportFailed }
        let key = try savedKey(for: request.provider)

        let http = try client.httpRequest(for: request, key: key)
        logger.log(.sending(request.provider, model: request.model, rows: request.rows.count))
        let response = try await transmit(http, to: request.provider)

        let text: String
        do {
            text = try client.answerText(from: response)
        } catch {
            throw Self.withoutKey(error, key)
        }
        return try AnswerParser.parse(text, for: request, date: now())
    }

    private func savedKey(for provider: ProviderID) throws(AdvisorError) -> APIKey {
        let stored: APIKey?
        do {
            stored = try keyStore.key(for: provider)
        } catch {
            throw .keyStoreFailed(error)
        }
        guard let stored else { throw .missingAPIKey(provider) }
        return stored
    }

    private func transmit(_ http: HTTPRequest, to provider: ProviderID) async throws(AdvisorError) -> HTTPResponse {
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
        logger.log(.received(provider, status: response.status))
        return response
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
