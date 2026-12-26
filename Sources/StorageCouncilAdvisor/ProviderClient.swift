import Foundation

/// How one provider is spoken to. A client builds the bytes to transmit and
/// reads the reply; it never touches the network, a key store or a log, so a
/// test can check both ends without a connection.
public protocol ProviderClient: Sendable {
    var provider: ProviderID { get }

    /// The request body, a pure function of the prepared request. It holds the
    /// instruction text, the model and the serialized rows, and nothing else the
    /// user has not seen except fixed request settings.
    func body(for request: PreparedRequest) throws(AdvisorError) -> Data

    func httpRequest(for request: PreparedRequest, key: APIKey) throws(AdvisorError) -> HTTPRequest

    /// Asks about one model, to learn whether the key works. It carries the
    /// key and the model's ID, and no body. `nil` when the ID cannot name a model.
    func modelLookup(_ model: String, key: APIKey) -> HTTPRequest?

    /// The answer text of a reply, or the error the status or the reply stands for.
    func answerText(from response: HTTPResponse) throws(AdvisorError) -> String
}

/// How long a reply may take and how long it may be. Slow models that reason
/// before answering (Claude Fable, OpenAI reasoning models) can spend minutes
/// and many thousand tokens on a request before the first byte of the reply,
/// because the request is not streamed. Reasoning tokens count against the
/// token limit, so it is generous.
enum ReplyBudget {
    /// Seconds without a reply before the request is given up. The reply
    /// arrives in one piece, so this covers the whole wait.
    static let timeout: TimeInterval = 600

    /// About 400 tokens a row for the answer and any reasoning, with a floor
    /// for a request of one row, up to the cap.
    static func tokens(rows: Int) -> Int {
        min(32_000, 4_000 + 400 * rows)
    }
}

extension ProviderClient {
    /// Failures every provider reports with the same statuses. Passes on 2xx.
    func checkStatus(_ response: HTTPResponse) throws(AdvisorError) {
        switch response.status {
        case 200..<300: return
        case 401, 403: throw .rejectedKey(provider)
        case 429: throw .rateLimited(provider)
        case 500...: throw .providerUnavailable(provider, status: response.status)
        default: throw .http(provider, status: response.status, errorType: Self.errorType(in: response.body))
        }
    }

    /// `error.type` of an error body, if it is a safe short token.
    static func errorType(in body: Data) -> String? {
        let envelope = try? JSONDecoder().decode(ErrorEnvelope.self, from: body)
        return AdvisorError.safeErrorType(envelope?.error?.type)
    }

    func encode<Body: Encodable>(_ body: Body) throws(AdvisorError) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(body) else { throw .malformedAnswer(.unexpectedResponse) }
        return data
    }
}

/// The error body both providers send: `{"error": {"type": "...", "message": "..."}}`.
/// Only the type is read, never the message.
private struct ErrorEnvelope: Decodable {
    struct Inner: Decodable { let type: String? }
    let error: Inner?
}
