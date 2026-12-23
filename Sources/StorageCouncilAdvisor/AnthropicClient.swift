import Foundation

/// The Anthropic Messages API (`POST /v1/messages`), spoken over plain HTTP
/// because no official Swift SDK exists. Request and reply shapes follow
/// Anthropic's raw HTTP reference, checked 2026-12-23.
///
/// The request sets no sampling parameters, which current models reject, and
/// asks for low effort: the task is a short judgement per row.
public struct AnthropicClient: ProviderClient {
    public let provider = ProviderID.anthropic

    static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    /// The API version header. It selects the request and reply format.
    static let apiVersion = "2026-10-21"
    static let timeout: TimeInterval = 120

    public init() {}

    struct Body: Encodable, Equatable {
        struct Message: Encodable, Equatable {
            let role: String
            let content: String
        }
        struct OutputConfig: Encodable, Equatable {
            let effort: String
        }
        let model: String
        let maxTokens: Int
        let system: String
        let messages: [Message]
        let outputConfig: OutputConfig

        enum CodingKeys: String, CodingKey {
            case model, system, messages
            case maxTokens = "max_tokens"
            case outputConfig = "output_config"
        }
    }

    /// Room for the reply: about 200 tokens a row for the answer and any
    /// reasoning, since reasoning tokens count against the limit.
    static func maxTokens(rows: Int) -> Int {
        min(16_000, 2_000 + 200 * rows)
    }

    func structuredBody(for request: PreparedRequest) -> Body {
        Body(
            model: request.model,
            maxTokens: Self.maxTokens(rows: request.rows.count),
            system: request.instruction,
            messages: [.init(role: "user", content: request.serializedRows)],
            outputConfig: .init(effort: "low")
        )
    }

    public func body(for request: PreparedRequest) throws(AdvisorError) -> Data {
        try encode(structuredBody(for: request))
    }

    public func httpRequest(for request: PreparedRequest, key: APIKey) throws(AdvisorError) -> HTTPRequest {
        let body = try body(for: request)
        return key.withValue { value in
            HTTPRequest(
                url: Self.endpoint, method: "POST",
                headers: ["content-type": "application/json", "x-api-key": value, "anthropic-version": Self.apiVersion,
                          "user-agent": "StorageCouncil", "accept-language": "en"],
                body: body, timeout: Self.timeout)
        }
    }

    public func answerText(from response: HTTPResponse) throws(AdvisorError) -> String {
        try checkStatus(response)
        struct Reply: Decodable {
            struct Block: Decodable {
                let type: String
                let text: String?
            }
            let content: [Block]?
            let stopReason: String?
            enum CodingKeys: String, CodingKey {
                case content
                case stopReason = "stop_reason"
            }
        }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: response.body), let blocks = reply.content else {
            throw .malformedAnswer(.unexpectedResponse)
        }
        switch reply.stopReason {
        case "end_turn", "stop_sequence": break
        case "max_tokens": throw .truncated(provider)
        case "refusal": throw .refused(provider)
        default: throw .malformedAnswer(.unexpectedResponse)
        }
        let text = blocks.filter { $0.type == "text" }.compactMap(\.text).joined()
        guard !text.isEmpty else { throw .malformedAnswer(.unexpectedResponse) }
        return text
    }
}
