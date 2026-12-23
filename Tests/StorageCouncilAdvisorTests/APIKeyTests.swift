import Foundation
import Testing
@testable import StorageCouncilAdvisor

@Suite("API key")
struct APIKeyTests {
    @Test("never prints its value", arguments: [Sentinel.keyText])
    func redacted(_ text: String) throws {
        let key = try #require(APIKey(text))
        let outputs = [
            "\(key)", String(describing: key), String(reflecting: key), key.description, key.debugDescription,
            "\(Mirror(reflecting: key).children.map { "\($0)" })", "\([key])", "\(Optional(key) as Any)",
        ]
        var dumped = ""
        dump(key, to: &dumped)
        for output in outputs + [dumped] {
            #expect(!output.contains(text), "the key appeared in: \(output)")
        }
        #expect(Mirror(reflecting: key).children.isEmpty)
    }

    @Test("trims surrounding whitespace from a pasted key")
    func trims() throws {
        let key = try #require(APIKey("  sk-abc123\n"))
        #expect(key.withValue { $0 } == "sk-abc123")
    }

    @Test("rejects empty keys, inner whitespace, control and non ASCII characters", arguments: [
        "", "   ", "sk abc", "sk-abc\r\nx-injected: 1", "sk-abc\nx", "sk-\u{0}abc", "sk-é", "sk-\u{200B}abc", "sk-abc\t1",
    ])
    func rejects(_ text: String) {
        #expect(APIKey(text) == nil)
    }

    @Test("limits the length")
    func length() {
        #expect(APIKey(String(repeating: "a", count: APIKey.maximumLength)) != nil)
        #expect(APIKey(String(repeating: "a", count: APIKey.maximumLength + 1)) == nil)
    }

    @Test("the fake store saves, reads and deletes")
    func store() throws {
        let store = FakeKeyStore()
        #expect(try store.key(for: .openAI) == nil)
        try store.save(Sentinel.key, for: .openAI)
        #expect(try store.key(for: .openAI) != nil)
        #expect(try store.key(for: .anthropic) == nil)
        try store.deleteKey(for: .openAI)
        #expect(try store.key(for: .openAI) == nil)
    }
}
