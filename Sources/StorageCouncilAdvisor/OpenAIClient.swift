import Foundation

/// The OpenAI Responses API (`POST /v1/responses`), over plain HTTP.
/// Request and reply shapes follow OpenAI's API reference, checked 2026-12-23
/// through a summarizing fetch, so the exact field names are worth one live check.
///
/// `reasoning.effort` is `low`: the task is a short judgement per row. A model
/// that takes no reasoning setting would reject the request, which surfaces as
/// an HTTP error; the setting has not been tried against a live key.
///
/// `store: false` asks OpenAI not to keep the response for later retrieval.
/// OpenAI still keeps API requests for abuse monitoring for up to 30 days.
public struct OpenAIClient: ProviderClient {
    public let provider = ProviderID.openAI

    static let endpoint = URL(string: "https://api.openai.com/v1/responses")!
    static let models = URL(string: "https://api.openai.com/v1/models")!
    static let timeout = ReplyBudget.timeout

    public init() {}

    struct Body: Encodable, Equatable {
        let model: String
        let instructions: String
        let input: String
        struct Reasoning: Encodable, Equatable {
            let effort: String
        }
        let maxOutputTokens: Int
        let reasoning: Reasoning
        let store: Bool

        enum CodingKeys: String, CodingKey {
            case model, instructions, input, reasoning, store
            case maxOutputTokens = "max_output_tokens"
        }
    }

    /// The limit counts reasoning tokens too, so it leaves room as the Anthropic client does.
    static func maxOutputTokens(rows: Int) -> Int { ReplyBudget.tokens(rows: rows) }

    func structuredBody(for request: PreparedRequest) -> Body {
        Body(
            model: request.model,
            instructions: request.instruction,
            input: request.serializedRows,
            maxOutputTokens: Self.maxOutputTokens(rows: request.rows.count),
            reasoning: .init(effort: "low"),
            store: false
        )
    }

    public func body(for request: PreparedRequest) throws(AdvisorError) -> Data {
        try encode(structuredBody(for: request))
    }

    public func httpRequest(for request: PreparedRequest, key: APIKey) throws(AdvisorError) -> HTTPRequest {
        let body = try body(for: request)
        let headers = headers(key).merging(["content-type": "application/json"]) { $1 }
        return HTTPRequest(url: Self.endpoint, method: "POST", headers: headers, body: body, timeout: Self.timeout)
    }

    public func modelLookup(_ model: String, key: APIKey) -> HTTPRequest? {
        guard let url = ModelLookup.url(Self.models, model: model) else { return nil }
        return HTTPRequest(url: url, method: "GET", headers: headers(key), body: Data(), timeout: ModelLookup.timeout)
    }

    private func headers(_ key: APIKey) -> [String: String] {
        key.withValue { value in
            ["authorization": "Bearer " + value, "user-agent": "StorageCouncil", "accept-language": "en"]
        }
    }

    public func answerText(from response: HTTPResponse) throws(AdvisorError) -> String {
        try checkStatus(response)
        struct Reply: Decodable {
            struct Incomplete: Decodable { let reason: String? }
            struct Failure: Decodable { let code: String? }
            struct Item: Decodable {
                struct Content: Decodable {
                    let type: String
                    let text: String?
                }
                let type: String
                let content: [Content]?
            }
            let status: String?
            let incompleteDetails: Incomplete?
            let error: Failure?
            let output: [Item]?

            enum CodingKeys: String, CodingKey {
                case status, error, output
                case incompleteDetails = "incomplete_details"
            }
        }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: response.body) else {
            throw .malformedAnswer(.unexpectedResponse)
        }
        switch reply.status {
        case nil, "completed": break
        case "incomplete":
            throw reply.incompleteDetails?.reason == "content_filter" ? .refused(provider) : .truncated(provider)
        case "failed":
            throw .http(provider, status: response.status, errorType: AdvisorError.safeErrorType(reply.error?.code))
        default:
            throw .malformedAnswer(.unexpectedResponse)
        }
        let contents = (reply.output ?? []).filter { $0.type == "message" }.flatMap { $0.content ?? [] }
        if contents.contains(where: { $0.type == "refusal" }) { throw .refused(provider) }
        let text = contents.filter { $0.type == "output_text" }.compactMap(\.text).joined()
        guard !text.isEmpty else { throw .malformedAnswer(.unexpectedResponse) }
        return text
    }
}
