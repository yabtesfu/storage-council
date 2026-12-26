import Foundation

/// Why an answer from a provider could not be used.
public enum MalformedAnswer: Equatable, Sendable {
    /// The response envelope had no text, or not the shape the provider documents.
    case unexpectedResponse
    case notJSON
    case wrongShape
    /// A field of one answer is missing, has the wrong type or is not one of the fixed values.
    case invalidField(id: Int?, field: String)
    case unknownRow(Int)
    case duplicateRow(Int)
    case missingRows([Int])
}

/// Every failure of preparing, sending or reading an advice request.
///
/// The cases carry only values this module controls: provider names, status
/// codes, a short error type from an allow listed character set and row
/// numbers. They never carry a key, a header, a request body or the text of a
/// response, because a provider can echo part of a key in its own message.
public enum AdvisorError: Error, Equatable, Sendable, CustomStringConvertible {
    case emptyRequest
    /// The model's ID cannot be one, so nothing was sent.
    case invalidModel
    case missingAPIKey(ProviderID)
    case keyStoreFailed(KeyStoreError)
    /// 401 or 403: the provider did not accept the key.
    case rejectedKey(ProviderID)
    case rateLimited(ProviderID)
    /// 5xx or 529.
    case providerUnavailable(ProviderID, status: Int)
    /// Any other status outside 200 to 299, with the provider's error type when it gave one.
    case http(ProviderID, status: Int, errorType: String?)
    case offline
    case timedOut
    case cancelled
    case transportFailed
    /// The provider declined to answer.
    case refused(ProviderID)
    /// The answer was cut off before it was complete.
    case truncated(ProviderID)
    case malformedAnswer(MalformedAnswer)

    public var description: String {
        switch self {
        case .emptyRequest: "There is nothing to send."
        case .invalidModel: "The model's ID is not valid, so nothing was sent."
        case .missingAPIKey(let provider): "No API key is saved for \(provider.displayName)."
        case .keyStoreFailed(let failure): "The key store failed: \(failure)."
        case .rejectedKey(let provider): "\(provider.displayName) did not accept the API key."
        case .rateLimited(let provider): "\(provider.displayName) is limiting requests. Try again later."
        case .providerUnavailable(let provider, let status): "\(provider.displayName) is unavailable (status \(status))."
        case .http(let provider, let status, let type):
            "\(provider.displayName) refused the request (status \(status)\(type.map { ", \($0)" } ?? ""))."
        case .offline: "The Mac is offline."
        case .timedOut: "The request timed out."
        case .cancelled: "The request was cancelled."
        case .transportFailed: "The request could not be sent."
        case .refused(let provider): "\(provider.displayName) declined to answer."
        case .truncated(let provider): "The answer from \(provider.displayName) was cut off."
        case .malformedAnswer(let reason): "The answer could not be read: \(reason)."
        }
    }

    /// An error type such as `invalid_request_error`, kept only when it is short
    /// and made of letters, digits and `_.-`, so a response cannot smuggle text in.
    static func safeErrorType(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty, raw.utf8.count <= 64,
              raw.utf8.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A)
                                    || $0 == 0x5F || $0 == 0x2E || $0 == 0x2D })
        else { return nil }
        return raw
    }
}

extension ProviderID {
    public var displayName: String {
        switch self {
        case .anthropic: "Anthropic Claude"
        case .openAI: "OpenAI"
        }
    }
}
