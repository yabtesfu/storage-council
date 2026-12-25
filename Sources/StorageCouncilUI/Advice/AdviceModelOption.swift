/// A model offered in the Settings menu. The lists are fixed: the app makes
/// no request to find out which models exist, and "Other…" covers the rest.
struct AdviceModelOption: Identifiable, Equatable, Sendable {
    /// US dollars per million tokens.
    struct Price: Equatable, Sendable {
        let input: String
        let output: String
    }

    /// The exact ID stored and sent.
    let id: String
    let name: String
    let price: Price?

    init(_ id: String, _ name: String, input: String, output: String) {
        self.id = id
        self.name = name
        self.price = Price(input: input, output: output)
    }

    /// A model known only by its ID.
    init(id: String) {
        self.id = id
        self.name = id
        self.price = nil
    }

    /// The name with its price, as one menu row shows it.
    var title: String {
        guard let price else { return name }
        return "\(name) (\(price.input) in, \(price.output) out)"
    }
}

/// The models the menu offers for one provider.
struct AdviceModelList: Equatable, Sendable {
    /// The models the provider's overview page features, cheapest first.
    var current: [AdviceModelOption]
    /// Older models that still work, newest first within each family.
    let earlier: [AdviceModelOption]

    var all: [AdviceModelOption] { current + earlier }

    /// When the lists below were last compared with the providers' pages.
    static let checked = "December 25, 2026"

    // Prices are for standard requests. Some models cost more for long ones,
    // from 100,000 input tokens at the earliest, far beyond at most 50 rows.
    //
    // Left out: models being retired, and models only approved customers can use.

    /// IDs and prices from https://platform.claude.com/docs/en/about-claude/models/overview
    /// and .../model-deprecations. Haiku 4.5 is left out because it does
    /// not support the effort setting every request carries.
    private static let anthropic = AdviceModelList(
        current: [
            AdviceModelOption("claude-haiku-5-5", "Claude Haiku 5.5", input: "$0.10", output: "$0.50"),
            AdviceModelOption("claude-sonnet-5-6", "Claude Sonnet 5.6", input: "$2", output: "$10"),
            AdviceModelOption("claude-opus-5-6", "Claude Opus 5.6", input: "$4", output: "$20"),
            AdviceModelOption("claude-fable-5-2", "Claude Fable 5.2", input: "$8", output: "$40"),
        ],
        earlier: [
            AdviceModelOption("claude-sonnet-5-5", "Claude Sonnet 5.5", input: "$2", output: "$10"),
            AdviceModelOption("claude-sonnet-5", "Claude Sonnet 5", input: "$2", output: "$10"),
            AdviceModelOption("claude-sonnet-4-6", "Claude Sonnet 4.6", input: "$3", output: "$15"),
            AdviceModelOption("claude-opus-5-5", "Claude Opus 5.5", input: "$4", output: "$20"),
            AdviceModelOption("claude-opus-5", "Claude Opus 5", input: "$5", output: "$25"),
            AdviceModelOption("claude-opus-4-8", "Claude Opus 4.8", input: "$5", output: "$25"),
            AdviceModelOption("claude-opus-4-7", "Claude Opus 4.7", input: "$5", output: "$25"),
            AdviceModelOption("claude-opus-4-6", "Claude Opus 4.6", input: "$5", output: "$25"),
            AdviceModelOption("claude-fable-5-1", "Claude Fable 5.1", input: "$10", output: "$50"),
            AdviceModelOption("claude-fable-5", "Claude Fable 5", input: "$10", output: "$50"),
        ])

    /// IDs from https://developers.openai.com/api/docs/models/all, prices from
    /// each model's own page. Only text models that the Responses API serves.
    /// The Pro models are left out because OpenAI says they can take several
    /// minutes and need background mode, which the app does not use. The open
    /// weight models have no listed price, and OpenAI does not recommend
    /// chat-latest, whose model changes, for API use.
    private static let openAI = AdviceModelList(
        current: [
            AdviceModelOption("gpt-6-luna", "GPT-6 Luna", input: "$0.10", output: "$0.50"),
            AdviceModelOption("gpt-6.1-terra", "GPT-6.1 Terra", input: "$1", output: "$5"),
            AdviceModelOption("gpt-6.2-sol", "GPT-6.2 Sol", input: "$2", output: "$10"),
            AdviceModelOption("gpt-6.3-astra", "GPT-6.3 Astra", input: "$8", output: "$40"),
        ],
        earlier: [
            AdviceModelOption("gpt-5.6-luna", "GPT-5.6 Luna", input: "$0.20", output: "$1.20"),
            AdviceModelOption("gpt-5.6-terra", "GPT-5.6 Terra", input: "$2", output: "$12"),
            AdviceModelOption("gpt-6.1-sol", "GPT-6.1 Sol", input: "$2", output: "$10"),
            AdviceModelOption("gpt-6-sol", "GPT-6 Sol", input: "$2", output: "$10"),
            AdviceModelOption("gpt-5.6-sol", "GPT-5.6 Sol", input: "$5", output: "$30"),
            AdviceModelOption("gpt-6.2-astra", "GPT-6.2 Astra", input: "$8", output: "$40"),
            AdviceModelOption("gpt-6-astra", "GPT-6 Astra", input: "$10", output: "$50"),
            AdviceModelOption("gpt-5.5", "GPT-5.5", input: "$5", output: "$30"),
            AdviceModelOption("gpt-5.4", "GPT-5.4", input: "$2.50", output: "$15"),
            AdviceModelOption("gpt-5.4-mini", "GPT-5.4 mini", input: "$0.75", output: "$4.50"),
            AdviceModelOption("gpt-5.2", "GPT-5.2", input: "$1.75", output: "$14"),
        ])

    /// The menu for a provider. Its default is always offered, even when the
    /// advisor module moves to a model these lists do not know yet.
    static func models(for provider: AdviceProvider) -> AdviceModelList {
        var list = switch provider.id {
        case .anthropic: anthropic
        case .openAI: openAI
        }
        if !list.all.contains(where: { $0.id == provider.defaultModel }) {
            list.current.insert(AdviceModelOption(id: provider.defaultModel), at: 0)
        }
        return list
    }
}

/// What the model menu has selected.
enum AdviceModelChoice: Hashable {
    case listed(String)
    /// Any model ID, typed by the user.
    case other
}
