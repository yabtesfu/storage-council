import Foundation

/// What a provider said about a key when asked to look up one model.
///
/// The lookup is free and runs no model. It does not show whether the account
/// has credit, which only a real request can.
public enum KeyCheck: Equatable, Sendable, CaseIterable {
    /// The key is valid and can see the model.
    case works
    /// The key is valid, but the model does not exist or is not open to it.
    case modelUnavailable
    /// The provider did not accept the key.
    case notAccepted
    /// The provider refuses without calling the key wrong: the key may be
    /// limited, or not allowed from this network or region.
    case forbidden
}

/// `GET /v1/models/{model}`, which both providers offer with the same meaning.
/// Checked 2026-12-26 in their API references. Both answered 401 to an invalid
/// key even when the model did not exist, so 404 is an answer about the model.
enum ModelLookup {
    /// A lookup is quick; a check should not leave the user waiting for minutes.
    static let timeout: TimeInterval = 30

    /// `nil` when the ID cannot name a model. The ID can be typed by the user,
    /// so everything that could change the path or add a query is encoded.
    static func url(_ models: URL, model: String) -> URL? {
        var allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        allowed.insert(charactersIn: "-._:")
        // "." and ".." would be read as folders of the path.
        guard model.contains(where: { $0 != "." }),
              let segment = model.addingPercentEncoding(withAllowedCharacters: allowed)
        else { return nil }
        return URL(string: models.absoluteString + "/" + segment)
    }
}

extension ProviderClient {
    /// Reads the reply to a model lookup, from its status and error code only.
    ///
    /// OpenAI also answers 401 to a good key, for example one not allowed from
    /// this network, so only the code `invalid_api_key` calls the key wrong.
    /// Anthropic sends no code, and its 401 is always about the key.
    func keyCheck(from response: HTTPResponse) throws(AdvisorError) -> KeyCheck {
        switch response.status {
        case 401:
            switch provider {
            case .anthropic: return .notAccepted
            case .openAI: return Self.errorCode(in: response.body) == "invalid_api_key" ? .notAccepted : .forbidden
            }
        case 403: return .forbidden
        case 404: return .modelUnavailable
        default:
            try checkStatus(response)
            return .works
        }
    }

    private static func errorCode(in body: Data) -> String? {
        (try? JSONDecoder().decode(CodedError.self, from: body))?.error?.code
    }
}

/// The part of OpenAI's error body that says why: `{"error": {"code": "..."}}`.
private struct CodedError: Decodable {
    struct Inner: Decodable { let code: String? }
    let error: Inner?
}
