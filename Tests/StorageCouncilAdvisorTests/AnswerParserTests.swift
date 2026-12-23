import Foundation
import Testing
@testable import StorageCouncilAdvisor

@Suite("Answer parser")
struct AnswerParserTests {
    let date = Date(timeIntervalSince1970: 1_700_000_000)

    func request(rows: Int = 2) throws -> PreparedRequest {
        try Requests.prepare((0..<rows).map { "/private/tmp/advisor-tests-nohome/casey/item\($0)" })
    }

    func parse(_ text: String, rows: Int = 2) throws -> [Verdict] {
        try AnswerParser.parse(text, for: request(rows: rows), date: date)
    }

    func expectMalformed(_ text: String, rows: Int = 2, _ expected: MalformedAnswer, sourceLocation: SourceLocation = #_sourceLocation) throws {
        #expect(throws: AdvisorError.malformedAnswer(expected), sourceLocation: sourceLocation) { try parse(text, rows: rows) }
    }

    @Test("reads a valid answer into verdicts in row order, with the provider as source")
    func valid() throws {
        let text = #"[{"id":1,"risk":"low","reason":"B","confidence":"low"},{"id":0,"risk":"high","reason":"A","confidence":"medium"}]"#
        let verdicts = try parse(text)
        #expect(verdicts.map(\.reason) == ["A", "B"])
        #expect(verdicts.map(\.risk) == [.high, .low])
        #expect(verdicts.map(\.confidence) == [.medium, .low])
        #expect(verdicts[0].source == .aiProvider(.anthropic, model: "test-model", date: date))
    }

    @Test("accepts one enclosing code fence")
    func fenced() throws {
        let verdicts = try parse("```json\n" + answerJSON(rows: 2) + "\n```")
        #expect(verdicts.count == 2)
        #expect(try parse("```\n" + answerJSON(rows: 2) + "\n```").count == 2)
    }

    @Test("accepts a fenced answer with Windows line endings")
    func fencedCRLF() throws {
        #expect(try parse("```json\r\n" + answerJSON(rows: 2) + "\r\n```").count == 2)
    }

    @Test("removes direction overrides and zero width characters from a reason")
    func formatCharacters() throws {
        let verdicts = try parse(#"[{"id":0,"risk":"low","reason":"a\u202Eb\u200Bc\u2066d","confidence":"low"}]"#, rows: 1)
        #expect(verdicts[0].reason == "abcd")
    }

    @Test("rejects text that is not JSON")
    func notJSON() throws {
        try expectMalformed("Sure! Here are the risks.", .notJSON)
        try expectMalformed("", .notJSON)
        try expectMalformed("Intro text\n" + answerJSON(rows: 2), .notJSON)
    }

    @Test("rejects JSON of the wrong shape")
    func wrongShape() throws {
        try expectMalformed(#"{"id":0}"#, .wrongShape)
        try expectMalformed(#"["x","y"]"#, .wrongShape)
        // A bare value is not a document the parser accepts, so it is not read at all.
        try expectMalformed("7", .notJSON)
    }

    @Test("rejects a bad id", arguments: [
        #"{"id":"0","risk":"low","reason":"r","confidence":"low"}"#,
        #"{"id":true,"risk":"low","reason":"r","confidence":"low"}"#,
        #"{"id":0.5,"risk":"low","reason":"r","confidence":"low"}"#,
        #"{"risk":"low","reason":"r","confidence":"low"}"#,
        #"{"id":null,"risk":"low","reason":"r","confidence":"low"}"#,
    ])
    func badID(_ entry: String) throws {
        try expectMalformed("[" + entry + "]", rows: 1, .invalidField(id: nil, field: "id"))
    }

    @Test("rejects rows that do not exist, repeats and gaps")
    func rowSet() throws {
        let one = #"{"id":0,"risk":"low","reason":"r","confidence":"low"}"#
        try expectMalformed("[" + one + #",{"id":5,"risk":"low","reason":"r","confidence":"low"}]"#, .unknownRow(5))
        try expectMalformed(#"[{"id":-1,"risk":"low","reason":"r","confidence":"low"}]"#, rows: 1, .unknownRow(-1))
        try expectMalformed("[" + one + "," + one + "]", .duplicateRow(0))
        try expectMalformed("[" + one + "]", .missingRows([1]))
        try expectMalformed("[]", .missingRows([0, 1]))
    }

    @Test("rejects a risk that is not exactly high, medium or low", arguments: [
        "safe", "SAFE", "High", "none", "", " low", "low ", "very high", "delete",
    ])
    func badRisk(_ risk: String) throws {
        try expectMalformed(#"[{"id":0,"risk":"\#(risk)","reason":"r","confidence":"low"}]"#, rows: 1,
                            .invalidField(id: 0, field: "risk"))
    }

    @Test("rejects a missing or non string risk and a bad confidence")
    func otherFields() throws {
        try expectMalformed(#"[{"id":0,"reason":"r","confidence":"low"}]"#, rows: 1, .invalidField(id: 0, field: "risk"))
        try expectMalformed(#"[{"id":0,"risk":1,"reason":"r","confidence":"low"}]"#, rows: 1, .invalidField(id: 0, field: "risk"))
        try expectMalformed(#"[{"id":0,"risk":"low","reason":"r","confidence":"certain"}]"#, rows: 1,
                            .invalidField(id: 0, field: "confidence"))
        try expectMalformed(#"[{"id":0,"risk":"low","reason":"r"}]"#, rows: 1, .invalidField(id: 0, field: "confidence"))
    }

    @Test("rejects an empty, blank, missing or over long reason")
    func reasons() throws {
        for reason in [#""""#, #""   \n ""#, "null", "5"] {
            try expectMalformed(#"[{"id":0,"risk":"low","reason":\#(reason),"confidence":"low"}]"#, rows: 1,
                                .invalidField(id: 0, field: "reason"))
        }
        let longest = String(repeating: "a", count: AnswerParser.maximumReasonLength)
        #expect(try parse(#"[{"id":0,"risk":"low","reason":"\#(longest)","confidence":"low"}]"#, rows: 1).count == 1)
        try expectMalformed(#"[{"id":0,"risk":"low","reason":"\#(longest)a","confidence":"low"}]"#, rows: 1,
                            .invalidField(id: 0, field: "reason"))
    }

    @Test("strips control characters from a reason and keeps line breaks")
    func controlCharacters() throws {
        let verdicts = try parse(#"[{"id":0,"risk":"low","reason":"a\u001b[2Jb\u0000c\nd","confidence":"low"}]"#, rows: 1)
        #expect(verdicts[0].reason == "a[2Jbc\nd")
    }

    @Test("a risk cannot be the word safe even when the reason says so")
    func noSafeCase() {
        #expect(RemovalRisk(rawValue: "safe") == nil)
        #expect(RemovalRisk.allCases.map(\.rawValue).sorted() == ["high", "low", "medium"])
    }
}
