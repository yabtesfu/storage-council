import Foundation

/// Reads a provider's answer into one verdict per row.
///
/// The answer is untrusted text. Nothing is guessed: a risk that is not exactly
/// `high`, `medium` or `low`, a missing field, a row that does not exist, a row
/// answered twice and a row left unanswered are all errors, so a half read
/// answer never reaches the user as advice. Only `what`, which carries no
/// judgement, may be missing; it is then not shown.
enum AnswerParser {
    /// Longest reason accepted, in characters. A longer one is an error rather
    /// than cut off, because a cut sentence changes what was said.
    static let maximumReasonLength = 2_000
    static let maximumWhatLength = 400

    static func parse(_ text: String, for request: PreparedRequest, date: Date) throws(AdvisorError) -> [Verdict] {
        let json = unfenced(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let data = json.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data) else {
            throw .malformedAnswer(.notJSON)
        }
        guard let entries = object as? [Any] else { throw .malformedAnswer(.wrongShape) }

        var verdicts: [Int: Verdict] = [:]
        for entry in entries {
            guard let fields = entry as? [String: Any] else { throw .malformedAnswer(.wrongShape) }
            guard let id = integer(fields["id"]) else { throw .malformedAnswer(.invalidField(id: nil, field: "id")) }
            guard request.rows.indices.contains(id) else { throw .malformedAnswer(.unknownRow(id)) }
            guard verdicts[id] == nil else { throw .malformedAnswer(.duplicateRow(id)) }
            guard let riskText = fields["risk"] as? String, let risk = RemovalRisk(rawValue: riskText) else {
                throw .malformedAnswer(.invalidField(id: id, field: "risk"))
            }
            guard let confidenceText = fields["confidence"] as? String, let confidence = Confidence(rawValue: confidenceText) else {
                throw .malformedAnswer(.invalidField(id: id, field: "confidence"))
            }
            guard let reason = cleaned(fields["reason"] as? String, limit: maximumReasonLength) else {
                throw .malformedAnswer(.invalidField(id: id, field: "reason"))
            }
            verdicts[id] = Verdict(
                risk: risk, reason: reason,
                source: .aiProvider(request.provider, model: request.model, date: date),
                confidence: confidence,
                what: cleaned(fields["what"] as? String, limit: maximumWhatLength))
        }
        let missing = request.rows.indices.filter { verdicts[$0] == nil }
        guard missing.isEmpty else { throw .malformedAnswer(.missingRows(Array(missing))) }
        return request.rows.indices.compactMap { verdicts[$0] }
    }

    /// A reply wrapped in one Markdown code fence is formatting, not content.
    private static func unfenced(_ text: String) -> String {
        guard text.hasPrefix("```"), text.hasSuffix("```"), text.count >= 6 else { return text }
        var lines = text.split(whereSeparator: \.isNewline).map(String.init)
        guard lines.count >= 3, lines.first?.hasPrefix("```") == true, lines.last == "```" else { return text }
        lines.removeFirst()
        lines.removeLast()
        return lines.joined(separator: "\n")
    }

    /// A whole number that is not a boolean, which JSON parsing also reads as a number.
    private static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        guard double == double.rounded(), abs(double) < 1e9 else { return nil }
        return number.intValue
    }

    /// The text without control or format characters, which could hide text,
    /// reorder it or move the cursor in a terminal. `nil` when empty or too long.
    private static func cleaned(_ field: String?, limit: Int) -> String? {
        guard let field else { return nil }
        var scalars = String.UnicodeScalarView()
        // Format characters (direction overrides, zero width spaces) can reorder or hide text as displayed.
        for scalar in field.unicodeScalars where scalar == "\n" || ![.control, .format].contains(scalar.properties.generalCategory) {
            scalars.append(scalar)
        }
        let text = String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= limit else { return nil }
        return text
    }
}
