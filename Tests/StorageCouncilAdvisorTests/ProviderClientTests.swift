import Foundation
import Testing
@testable import StorageCouncilAdvisor

@Suite("Provider clients")
struct ProviderClientTests {
    let paths = ["/private/tmp/advisor-tests-nohome/casey/Library/Caches/com.example.app",
                 "/private/tmp/advisor-tests-nohome/casey/.npm"]

    func json(_ data: Data) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: Request bodies

    @Test("the Anthropic body is the prepared request and fixed settings, nothing else")
    func anthropicBody() throws {
        let request = try Requests.prepare(paths, provider: .anthropic, model: "claude-test")
        let object = try json(AnthropicClient().body(for: request))
        #expect(Set(object.keys) == ["model", "max_tokens", "system", "messages", "output_config"])
        #expect(object["model"] as? String == "claude-test")
        #expect(object["system"] as? String == request.instruction)
        let messages = try #require(object["messages"] as? [[String: Any]])
        #expect(messages.count == 1)
        #expect(Set(messages[0].keys) == ["role", "content"])
        #expect(messages[0]["role"] as? String == "user")
        #expect(messages[0]["content"] as? String == request.serializedRows)
        let config = try #require(object["output_config"] as? [String: Any])
        #expect(Set(config.keys) == ["effort"] && config["effort"] as? String == "low")
        #expect(object["max_tokens"] as? Int == 4_800)
        for forbidden in ["temperature", "top_p", "top_k", "thinking"] { #expect(object[forbidden] == nil) }
    }

    @Test("the OpenAI body is the prepared request and fixed settings, nothing else")
    func openAIBody() throws {
        let request = try Requests.prepare(paths, provider: .openAI, model: "gpt-test")
        let object = try json(OpenAIClient().body(for: request))
        #expect(Set(object.keys) == ["model", "instructions", "input", "max_output_tokens", "reasoning", "store"])
        let reasoning = try #require(object["reasoning"] as? [String: Any])
        #expect(Set(reasoning.keys) == ["effort"] && reasoning["effort"] as? String == "low")
        #expect(object["model"] as? String == "gpt-test")
        #expect(object["instructions"] as? String == request.instruction)
        #expect(object["input"] as? String == request.serializedRows)
        #expect(object["store"] as? Bool == false)
        #expect(object["max_output_tokens"] as? Int == 4_800)
    }

    @Test("a body holds no category name and no field the sheet did not show", arguments: ProviderID.allCases)
    func bodyHasOnlyShownText(_ provider: ProviderID) throws {
        let request = try Requests.prepare(paths, provider: provider)
        let client: any ProviderClient = provider == .anthropic ? AnthropicClient() : OpenAIClient()
        let text = try #require(String(data: client.body(for: request), encoding: .utf8))
        #expect(!text.contains("CATEGORY-SENTINEL") && !text.contains("categoryName"))
        // Every string the body holds is one of the strings the confirmation sheet shows.
        let shown = [request.instruction, request.serializedRows, request.model]
        let object = try json(client.body(for: request))
        var strings: [String] = []
        func collect(_ value: Any) {
            if let string = value as? String { strings.append(string) }
            if let array = value as? [Any] { array.forEach(collect) }
            if let dictionary = value as? [String: Any] { dictionary.values.forEach(collect) }
        }
        collect(object)
        let fixed: Set<String> = ["user", "low"]
        for string in strings { #expect(shown.contains(string) || fixed.contains(string), "unexpected text in body: \(string)") }
    }

    @Test("rows kept private are in no body", arguments: ProviderID.allCases)
    func privateRowsNeverReachTheBody(_ provider: ProviderID) throws {
        let secret = "/private/tmp/advisor-tests-nohome/casey/Library/Mail/V10/SECRETMAILBOX/msg.emlx"
        let preparer = RequestPreparer(
            home: Requests.home,
            usersFolder: URL(filePath: "/private/tmp/advisor-tests-nohome", directoryHint: .isDirectory),
            systemPrivateFolders: [], accountNames: [])
        let request = try preparer.prepare(
            items: [Requests.item(secret), Requests.item(paths[1])], provider: provider, model: "m")
        #expect(request.excluded.count == 1 && request.rows.count == 1)
        let client: any ProviderClient = provider == .anthropic ? AnthropicClient() : OpenAIClient()
        let text = try #require(String(data: client.body(for: request), encoding: .utf8))
        #expect(!text.contains("SECRETMAILBOX"))
    }

    @Test("the reply limit grows with the rows and stops at its cap")
    func replyLimit() {
        #expect(AnthropicClient.maxTokens(rows: 1) == 4_400)
        #expect(AnthropicClient.maxTokens(rows: 50) == 24_000)
        #expect(AnthropicClient.maxTokens(rows: 1_000) == 32_000)
        #expect(OpenAIClient.maxOutputTokens(rows: 1) == 4_400)
        #expect(OpenAIClient.maxOutputTokens(rows: 50) == 24_000)
        #expect(OpenAIClient.maxOutputTokens(rows: 1_000) == 32_000)
        // Rows beyond the request limit cannot be sent, so the largest real request fits under the cap.
        #expect(AnthropicClient.maxTokens(rows: RequestPreparer.maximumRows) < 32_000)
    }

    // MARK: HTTP requests

    @Test("a slow model has ten minutes to reply, on both providers")
    func timeouts() throws {
        let request = try Requests.prepare(paths)
        #expect(try AnthropicClient().httpRequest(for: request, key: Sentinel.key).timeout == 600)
        #expect(try OpenAIClient().httpRequest(for: request, key: Sentinel.key).timeout == 600)
    }

    @Test("the Anthropic request goes to the documented endpoint with the key in x-api-key only")
    func anthropicHTTP() throws {
        let request = try Requests.prepare(paths, provider: .anthropic)
        let http = try AnthropicClient().httpRequest(for: request, key: Sentinel.key)
        #expect(http.url.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(http.method == "POST")
        #expect(Set(http.headers.keys) == ["content-type", "x-api-key", "anthropic-version", "user-agent", "accept-language"])
        #expect(http.headers["user-agent"] == "StorageCouncil" && http.headers["accept-language"] == "en")
        #expect(http.headers["x-api-key"] == Sentinel.keyText)
        #expect(http.headers["anthropic-version"] == "2026-10-21")
        #expect(http.headers["content-type"] == "application/json")
        #expect(http.body == (try AnthropicClient().body(for: request)))
        #expect(!String(decoding: http.body, as: UTF8.self).contains(Sentinel.keyText))
        #expect(!http.url.absoluteString.contains(Sentinel.keyText))
    }

    @Test("the OpenAI request goes to the documented endpoint with the key as a bearer token only")
    func openAIHTTP() throws {
        let request = try Requests.prepare(paths, provider: .openAI)
        let http = try OpenAIClient().httpRequest(for: request, key: Sentinel.key)
        #expect(http.url.absoluteString == "https://api.openai.com/v1/responses")
        #expect(http.method == "POST")
        #expect(Set(http.headers.keys) == ["content-type", "authorization", "user-agent", "accept-language"])
        #expect(http.headers["authorization"] == "Bearer " + Sentinel.keyText)
        #expect(http.body == (try OpenAIClient().body(for: request)))
        #expect(!String(decoding: http.body, as: UTF8.self).contains(Sentinel.keyText))
    }

    @Test("a request prints header names but never values", arguments: ProviderID.allCases)
    func requestDescription(_ provider: ProviderID) throws {
        let request = try Requests.prepare(paths, provider: provider)
        let client: any ProviderClient = provider == .anthropic ? AnthropicClient() : OpenAIClient()
        let http = try client.httpRequest(for: request, key: Sentinel.key)
        var dumped = ""
        dump(http, to: &dumped)
        for text in ["\(http)", String(reflecting: http), http.description, dumped] {
            #expect(!text.contains(Sentinel.keyText))
        }
    }

    // MARK: Anthropic replies

    func reply(status: Int = 200, _ body: String) -> HTTPResponse { HTTPResponse(status: status, body: Data(body.utf8)) }

    @Test("reads the text of a finished Anthropic reply and joins its text blocks")
    func anthropicText() throws {
        let body = #"{"content":[{"type":"thinking","thinking":"x"},{"type":"text","text":"[1"},{"type":"text","text":"]"}],"stop_reason":"end_turn"}"#
        #expect(try AnthropicClient().answerText(from: reply(body)) == "[1]")
    }

    @Test("maps Anthropic stop reasons and shapes to errors")
    func anthropicErrors() {
        let client = AnthropicClient()
        func error(_ body: String) -> AdvisorError? {
            do { _ = try client.answerText(from: reply(body)); return nil } catch { return error }
        }
        #expect(error(#"{"content":[{"type":"text","text":"x"}],"stop_reason":"max_tokens"}"#) == .truncated(.anthropic))
        #expect(error(#"{"content":[],"stop_reason":"refusal"}"#) == .refused(.anthropic))
        #expect(error(#"{"content":[{"type":"text","text":"x"}],"stop_reason":"tool_use"}"#) == .malformedAnswer(.unexpectedResponse))
        #expect(error(#"{"content":[{"type":"text","text":"x"}]}"#) == .malformedAnswer(.unexpectedResponse))
        #expect(error(#"{"content":[{"type":"text","text":""}],"stop_reason":"end_turn"}"#) == .malformedAnswer(.unexpectedResponse))
        #expect(error(#"{"content":[{"type":"thinking"}],"stop_reason":"end_turn"}"#) == .malformedAnswer(.unexpectedResponse))
        #expect(error("not json") == .malformedAnswer(.unexpectedResponse))
        #expect(error("{}") == .malformedAnswer(.unexpectedResponse))
    }

    // MARK: OpenAI replies

    @Test("reads the text of a completed OpenAI reply")
    func openAIText() throws {
        let body = #"{"status":"completed","output":[{"type":"reasoning"},{"type":"message","content":[{"type":"output_text","text":"[1]"}]}]}"#
        #expect(try OpenAIClient().answerText(from: reply(body)) == "[1]")
    }

    @Test("maps OpenAI statuses, refusals and shapes to errors")
    func openAIErrors() {
        let client = OpenAIClient()
        func error(_ body: String) -> AdvisorError? {
            do { _ = try client.answerText(from: reply(body)); return nil } catch { return error }
        }
        #expect(error(#"{"status":"incomplete","incomplete_details":{"reason":"max_output_tokens"},"output":[]}"#) == .truncated(.openAI))
        #expect(error(#"{"status":"incomplete","incomplete_details":{"reason":"content_filter"},"output":[]}"#) == .refused(.openAI))
        #expect(error(#"{"status":"completed","output":[{"type":"message","content":[{"type":"refusal","refusal":"no"}]}]}"#) == .refused(.openAI))
        #expect(error(#"{"status":"failed","error":{"code":"server_error","message":"leak \#(Sentinel.keyText)"}}"#)
                == .http(.openAI, status: 200, errorType: "server_error"))
        #expect(error(#"{"status":"cancelled","output":[]}"#) == .malformedAnswer(.unexpectedResponse))
        #expect(error(#"{"status":"completed","output":[]}"#) == .malformedAnswer(.unexpectedResponse))
        #expect(error("[]") == .malformedAnswer(.unexpectedResponse))
    }

    // MARK: Statuses

    @Test("maps HTTP statuses to errors without reading the message", arguments: ProviderID.allCases)
    func statuses(_ provider: ProviderID) {
        let client: any ProviderClient = provider == .anthropic ? AnthropicClient() : OpenAIClient()
        func error(_ status: Int, _ body: String = "{}") -> AdvisorError? {
            do { _ = try client.answerText(from: reply(status: status, body)); return nil } catch { return error }
        }
        #expect(error(401) == .rejectedKey(provider))
        #expect(error(403) == .rejectedKey(provider))
        #expect(error(429) == .rateLimited(provider))
        #expect(error(500) == .providerUnavailable(provider, status: 500))
        #expect(error(529) == .providerUnavailable(provider, status: 529))
        #expect(error(400, #"{"error":{"type":"invalid_request_error","message":"bad \#(Sentinel.keyText)"}}"#)
                == .http(provider, status: 400, errorType: "invalid_request_error"))
        #expect(error(404, "<html>") == .http(provider, status: 404, errorType: nil))
        // An error type that is not a short plain token is dropped.
        #expect(error(400, #"{"error":{"type":"has space and \#(Sentinel.keyText)"}}"#) == .http(provider, status: 400, errorType: nil))
        #expect(error(400, #"{"error":{"type":"\#(String(repeating: "a", count: 65))"}}"#) == .http(provider, status: 400, errorType: nil))
        #expect(error(302) == .http(provider, status: 302, errorType: nil))
    }

    @Test("default models are named and differ by provider")
    func defaultModels() {
        #expect(ProviderID.anthropic.defaultModel == "claude-haiku-5-5")
        #expect(ProviderID.openAI.defaultModel == "gpt-6-luna")
    }
}
