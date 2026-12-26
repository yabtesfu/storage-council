import Foundation
import Testing
@testable import StorageCouncilAdvisor

@Suite("Key check")
struct KeyCheckTests {
    private func service(
        _ transport: FakeTransport, keys: [ProviderID: APIKey] = [.anthropic: Sentinel.key, .openAI: Sentinel.key],
        failure: KeyStoreError? = nil, logger: RecordingLogger = RecordingLogger()
    ) -> AdvisorService {
        AdvisorService(transport: transport, keyStore: FakeKeyStore(keys: keys, failure: failure), logger: logger)
    }

    @Test("asks Anthropic about one model, with the key in x-api-key only and no body")
    func anthropicLookup() async throws {
        let transport = FakeTransport(status: 200, body: "{}")
        #expect(try await service(transport).checkKey(for: .anthropic, model: "claude-haiku-5-5") == .works)
        #expect(transport.requests.count == 1)
        let sent = try #require(transport.requests.first)
        #expect(sent.method == "GET")
        #expect(sent.url.absoluteString == "https://api.anthropic.com/v1/models/claude-haiku-5-5")
        #expect(sent.headers == ["x-api-key": Sentinel.keyText, "anthropic-version": "2026-10-21",
                                 "user-agent": "StorageCouncil", "accept-language": "en"])
        #expect(sent.body.isEmpty)
        #expect(sent.timeout == 30)
    }

    @Test("asks OpenAI about one model, with the key as a bearer token only and no body")
    func openAILookup() async throws {
        let transport = FakeTransport(status: 200, body: "{}")
        #expect(try await service(transport).checkKey(for: .openAI, model: "gpt-6-luna") == .works)
        #expect(transport.requests.count == 1)
        let sent = try #require(transport.requests.first)
        #expect(sent.method == "GET")
        #expect(sent.url.absoluteString == "https://api.openai.com/v1/models/gpt-6-luna")
        #expect(sent.headers == ["authorization": "Bearer " + Sentinel.keyText, "user-agent": "StorageCouncil", "accept-language": "en"])
        #expect(sent.body.isEmpty)
    }

    @Test("reads the answer from the status", arguments: ProviderID.allCases, [
        (200, KeyCheck.works), (401, .notAccepted), (403, .forbidden), (404, .modelUnavailable),
    ])
    func outcomes(_ provider: ProviderID, _ expected: (status: Int, check: KeyCheck)) async throws {
        let transport = FakeTransport(status: expected.status, body: #"{"error":{"type":"some_error","code":"invalid_api_key","message":"\#(Sentinel.keyText)"}}"#)
        #expect(try await service(transport).checkKey(for: provider, model: "m") == expected.check)
    }

    @Test("a 401 calls the key wrong only when the provider does", arguments: [
        (#"{"error":{"code":"invalid_api_key"}}"#, KeyCheck.notAccepted), (#"{"error":{"code":"ip_not_authorized"}}"#, .forbidden),
        (#"{"error":{"code":null}}"#, .forbidden), ("", .forbidden),
    ])
    func unauthorized(_ expected: (body: String, openAI: KeyCheck)) async throws {
        let service = service(FakeTransport(status: 401, body: expected.body))
        #expect(try await service.checkKey(for: .openAI, model: "m") == expected.openAI)
        #expect(try await service.checkKey(for: .anthropic, model: "m") == .notAccepted)
    }

    @Test("a check that did not finish is an error, not a verdict on the key", arguments: [
        (302, AdvisorError.http(.openAI, status: 302, errorType: nil)),
        (429, .rateLimited(.openAI)),
        (503, .providerUnavailable(.openAI, status: 503)),
    ])
    func unfinished(_ expected: (status: Int, error: AdvisorError)) async {
        await #expect(throws: expected.error) {
            try await service(FakeTransport(status: expected.status, body: "")).checkKey(for: .openAI, model: "m")
        }
    }

    @Test("being offline is an error, not a verdict on the key")
    func offline() async {
        await #expect(throws: AdvisorError.offline) {
            try await service(FakeTransport(.failure(.offline))).checkKey(for: .anthropic, model: "m")
        }
    }

    @Test("without a saved key nothing is sent")
    func noKey() async {
        let transport = FakeTransport(status: 200, body: "{}")
        await #expect(throws: AdvisorError.missingAPIKey(.openAI)) {
            try await service(transport, keys: [.anthropic: Sentinel.key]).checkKey(for: .openAI, model: "m")
        }
        await #expect(throws: AdvisorError.keyStoreFailed(.unreadableItem)) {
            try await service(transport, failure: .unreadableItem).checkKey(for: .openAI, model: "m")
        }
        #expect(transport.requests.isEmpty)
    }

    @Test("a typed model stays one part of the path", arguments: [
        ("a/../../secret", "/v1/models/a%2F..%2F..%2Fsecret"), ("m?x=1#y", "/v1/models/m%3Fx%3D1%23y"),
        ("two words", "/v1/models/two%20words"), ("ft:gpt:me", "/v1/models/ft:gpt:me"), ("é", "/v1/models/%C3%A9"),
        ("%2e%2e", "/v1/models/%252e%252e"),
    ])
    func typedModel(_ model: String, _ path: String) async throws {
        let transport = FakeTransport(status: 200, body: "{}")
        _ = try await service(transport).checkKey(for: .openAI, model: model)
        #expect(transport.requests.map(\.url.absoluteString) == ["https://api.openai.com" + path])
    }

    @Test("an ID that cannot name a model sends nothing", arguments: ["", ".", ".."])
    func impossibleModel(_ model: String) async throws {
        let transport = FakeTransport(status: 200, body: "{}")
        await #expect(throws: AdvisorError.invalidModel) { try await service(transport).checkKey(for: .anthropic, model: model) }
        #expect(transport.requests.isEmpty)
    }

    @Test("the key is in no log, error or description", arguments: [200, 401, 418, 500])
    func keyStaysHidden(_ status: Int) async {
        let logger = RecordingLogger()
        let transport = FakeTransport(status: status, body: #"{"error":{"type":"\#(Sentinel.keyText)","message":"\#(Sentinel.keyText)"}}"#)
        var shown = ""
        do {
            shown = String(reflecting: try await service(transport, logger: logger).checkKey(for: .openAI, model: "m"))
        } catch {
            shown = "\(error) \(String(reflecting: error))"
        }
        #expect(logger.events.first == .checkingKey(.openAI, model: "m"))
        #expect(!(shown + logger.text + transport.requests.map { "\($0) \(String(reflecting: $0))" }.joined()).contains("SENTINEL"))
    }
}
