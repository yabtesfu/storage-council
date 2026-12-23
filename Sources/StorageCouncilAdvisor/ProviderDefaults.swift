import Foundation

extension ProviderID {
    /// The model used until the user picks another. The confirmation sheet
    /// always shows the model that will be sent.
    ///
    /// Both are the cheapest current model of the provider, which is enough for
    /// a short judgement per row. The OpenAI identifier was read from OpenAI's
    /// model pages through a summarizing fetch and has not been tried with a key.
    public var defaultModel: String {
        switch self {
        case .anthropic: "claude-haiku-5-5"
        case .openAI: "gpt-6-luna"
        }
    }
}
