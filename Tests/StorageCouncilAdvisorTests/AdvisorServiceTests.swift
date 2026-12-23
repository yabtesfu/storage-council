import Foundation
import Testing
@testable import StorageCouncilAdvisor

@Suite("Advisor service")
struct AdvisorServiceTests {
    let paths = ["/private/tmp/advisor-tests-nohome/casey/.npm", "/private/tmp/advisor-tests-nohome/casey/.cargo/registry"]
    let date = Date(timeIntervalSince1970: 1_700_000_000)

    func anthropicReply(_ answer: String) -> String {
        let escaped = answer.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return #"{"content":[{"type":"text","text":"\#(escaped)"}],"stop_reason":"end_turn"}"#
    }

    func service(
        _ transport: FakeTransport, keys: [ProviderID: APIKey] = [.anthropic: Sentinel.key, .openAI: Sentinel.key],
        failure: KeyStoreError? = nil, logger: RecordingLogger = RecordingLogger()
    ) -> AdvisorService {
        AdvisorService(transport: transport, keyStore: FakeKeyStore(keys: keys, failure: failure), logger: logger, now: { date })
    }

    // MARK: What is transmitted

    @Test("transmits exactly the body built from the prepared request, once, to the provider's endpoint")
    func transmitsOnlyThePreparedRequest() async throws {
        let request = try Requests.prepare(paths)
        let transport = FakeTransport(status: 200, body: anthropicReply(answerJSON(rows: 2)))
        let verdicts = try await service(transport).send(request)

        #expect(verdicts.count == 2)
        let sent = try #require(transport.requests.first)
        #expect(transport.requests.count == 1)
        #expect(sent.body == (try AnthropicClient().body(for: request)))
        #expect(sent.url == AnthropicClient.endpoint)
        let text = String(decoding: sent.body, as: UTF8.self)
        #expect(!text.contains("CATEGORY-SENTINEL"))
    }

    @Test("the OpenAI path sends the OpenAI body and the OpenAI header")
    func openAIPath() async throws {
        let request = try Requests.prepare(paths, provider: .openAI)
        let reply = #"{"status":"completed","output":[{"type":"message","content":[{"type":"output_text","text":"\#(answerJSON(rows: 2).replacingOccurrences(of: "\"", with: "\\\""))"}]}]}"#
        let transport = FakeTransport(status: 200, body: reply)
        _ = try await service(transport).send(request)
        let sent = try #require(transport.requests.first)
        #expect(sent.body == (try OpenAIClient().body(for: request)))
        #expect(sent.headers["authorization"] == "Bearer " + Sentinel.keyText)
    }

    @Test("verdicts carry the provider, model and date")
    func verdictSource() async throws {
        let request = try Requests.prepare(paths, model: "claude-test")
        let verdicts = try await service(FakeTransport(status: 200, body: anthropicReply(answerJSON(rows: 2)))).send(request)
        for verdict in verdicts {
            #expect(verdict.source == .aiProvider(.anthropic, model: "claude-test", date: date))
            #expect(verdict.confidence == .high)
        }
    }

    // MARK: Failures before anything is sent

    @Test("an empty request sends nothing")
    func emptyRequest() async throws {
        let transport = FakeTransport(status: 200, body: "{}")
        let request = try Requests.prepare([])
        await expectError(.emptyRequest, transport: transport) { try await service(transport).send(request) }
        #expect(transport.requests.isEmpty)
    }

    @Test("a missing key sends nothing")
    func missingKey() async throws {
        let transport = FakeTransport(status: 200, body: "{}")
        let request = try Requests.prepare(paths)
        await expectError(.missingAPIKey(.anthropic), transport: transport) {
            try await service(transport, keys: [.openAI: Sentinel.key]).send(request)
        }
        #expect(transport.requests.isEmpty)
    }

    @Test("a key store failure sends nothing")
    func keyStoreFailure() async throws {
        let transport = FakeTransport(status: 200, body: "{}")
        let request = try Requests.prepare(paths)
        await expectError(.keyStoreFailed(.unavailable(status: -25308)), transport: transport) {
            try await service(transport, failure: .unavailable(status: -25308)).send(request)
        }
        #expect(transport.requests.isEmpty)
    }

    @Test("a provider with no client is an error, not a send")
    func unknownProvider() async throws {
        let transport = FakeTransport(status: 200, body: "{}")
        let request = try Requests.prepare(paths, provider: .openAI)
        let only = AdvisorService(transport: transport, keyStore: FakeKeyStore(keys: [.openAI: Sentinel.key]), clients: [AnthropicClient()])
        await expectError(.transportFailed, transport: transport) { try await only.send(request) }
        #expect(transport.requests.isEmpty)
    }

    // MARK: Every failure, with the key echoed back by the provider

    /// Each case makes the provider (or the transport) fail while the response
    /// echoes the key, then checks that nothing the caller or the log sees holds it.
    struct Failure: Sendable, CustomTestStringConvertible {
        let name: String
        let provider: ProviderID
        let result: Result<HTTPResponse, TransportFailure>
        let expected: AdvisorError
        var testDescription: String { name }
    }

    static func response(_ status: Int, _ body: String) -> Result<HTTPResponse, TransportFailure> {
        .success(HTTPResponse(status: status, body: Data(body.utf8)))
    }

    static let echo = "invalid key \(Sentinel.keyText) in x-api-key"
    static let failures: [Failure] = [
        Failure(name: "401", provider: .anthropic,
                result: response(401, #"{"error":{"type":"authentication_error","message":"\#(echo)"}}"#),
                expected: .rejectedKey(.anthropic)),
        Failure(name: "403 openai", provider: .openAI, result: response(403, echo), expected: .rejectedKey(.openAI)),
        Failure(name: "429", provider: .anthropic, result: response(429, echo), expected: .rateLimited(.anthropic)),
        Failure(name: "500", provider: .openAI, result: response(500, echo), expected: .providerUnavailable(.openAI, status: 500)),
        Failure(name: "529", provider: .anthropic, result: response(529, echo), expected: .providerUnavailable(.anthropic, status: 529)),
        Failure(name: "400 with type", provider: .anthropic,
                result: response(400, #"{"error":{"type":"invalid_request_error","message":"\#(echo)"}}"#),
                expected: .http(.anthropic, status: 400, errorType: "invalid_request_error")),
        Failure(name: "400 echoing key as type", provider: .openAI,
                result: response(400, #"{"error":{"type":"\#(Sentinel.keyText)"}}"#),
                expected: .http(.openAI, status: 400, errorType: nil)),
        Failure(name: "offline", provider: .anthropic, result: .failure(.offline), expected: .offline),
        Failure(name: "timeout", provider: .openAI, result: .failure(.timedOut), expected: .timedOut),
        Failure(name: "cancelled", provider: .anthropic, result: .failure(.cancelled), expected: .cancelled),
        Failure(name: "other transport failure", provider: .anthropic, result: .failure(.other), expected: .transportFailed),
        Failure(name: "not an envelope", provider: .anthropic, result: response(200, echo), expected: .malformedAnswer(.unexpectedResponse)),
        Failure(name: "truncated", provider: .anthropic,
                result: response(200, #"{"content":[{"type":"text","text":"\#(echo)"}],"stop_reason":"max_tokens"}"#),
                expected: .truncated(.anthropic)),
        Failure(name: "refused", provider: .openAI,
                result: response(200, #"{"status":"completed","output":[{"type":"message","content":[{"type":"refusal","refusal":"\#(echo)"}]}]}"#),
                expected: .refused(.openAI)),
        Failure(name: "answer is not json", provider: .anthropic,
                result: response(200, #"{"content":[{"type":"text","text":"\#(echo)"}],"stop_reason":"end_turn"}"#),
                expected: .malformedAnswer(.notJSON)),
        Failure(name: "answer has a bad risk", provider: .anthropic,
                result: response(200, #"{"content":[{"type":"text","text":"[{\"id\":0,\"risk\":\"\#(Sentinel.keyText)\",\"reason\":\"r\",\"confidence\":\"low\"}]"}],"stop_reason":"end_turn"}"#),
                expected: .malformedAnswer(.invalidField(id: 0, field: "risk"))),
    ]

    @Test("each failure is reported as itself and never shows the key", arguments: failures)
    func failureNeverLeaksTheKey(_ failure: Failure) async throws {
        let request = try Requests.prepare([paths[0]], provider: failure.provider)
        let transport = FakeTransport(failure.result)
        let logger = RecordingLogger()

        var caught: AdvisorError?
        do { _ = try await service(transport, logger: logger).send(request) } catch { caught = error }

        let error = try #require(caught)
        #expect(error == failure.expected)
        let seen = [error.description, "\(error)", String(describing: error), String(reflecting: error), logger.text]
        for text in seen {
            #expect(!text.contains(Sentinel.keyText), "the key appeared in: \(text)")
        }
        #expect(logger.events.contains { if case .failed = $0 { true } else { false } })
    }

    @Test("the log of a successful send holds counts and statuses only")
    func successLog() async throws {
        let logger = RecordingLogger()
        let request = try Requests.prepare(paths)
        _ = try await service(FakeTransport(status: 200, body: anthropicReply(answerJSON(rows: 2))), logger: logger).send(request)
        #expect(logger.events == [.sending(.anthropic, model: "test-model", rows: 2), .received(.anthropic, status: 200)])
        #expect(!logger.text.contains(Sentinel.keyText) && !logger.text.contains("casey") && !logger.text.contains("Reason"))
    }

    private func expectError(
        _ expected: AdvisorError, transport: FakeTransport, sourceLocation: SourceLocation = #_sourceLocation,
        _ body: () async throws -> [Verdict]
    ) async {
        do {
            _ = try await body()
            Issue.record("expected \(expected)", sourceLocation: sourceLocation)
        } catch let error as AdvisorError {
            #expect(error == expected, sourceLocation: sourceLocation)
        } catch {
            Issue.record("unexpected error type", sourceLocation: sourceLocation)
        }
    }
}
