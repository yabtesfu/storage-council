import SwiftUI

/// The full advice for the selected rows, shown beside the table.
struct AdviceInspector: View {
    let advisor: AdvisorModel
    let rows: [ItemRow]
    let categoryName: String

    var body: some View {
        Group {
            switch rows.count {
            case 0:
                ContentUnavailableView(
                    "No item selected",
                    systemImage: "sidebar.trailing",
                    description: Text("Select an item to see what it is and what removing it would cost."))
            case 1:
                ScrollView { SingleItemAdvice(advisor: advisor, row: rows[0], categoryName: categoryName).padding() }
            default:
                ScrollView { SelectionAdvice(advisor: advisor, rows: rows, categoryName: categoryName).padding() }
            }
        }
        .inspectorColumnWidth(min: 260, ideal: 320, max: 420)
    }
}

private struct SingleItemAdvice: View {
    let advisor: AdvisorModel
    let row: ItemRow
    let categoryName: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var advice: ItemAdvice { advisor.advice[row.id] ?? ItemAdvice() }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(row.name)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                    .textSelection(.enabled)
                Text("\(row.item.kind == .folder ? "Folder" : "File"), \(formatted(row.size))")
                    .foregroundStyle(.secondary)
                Text(row.location)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            if let shown = advice.shown {
                VStack(alignment: .leading, spacing: 6) {
                    RiskBadge(risk: shown.risk, highlighted: advisor.justAnswered.contains(row.id), prominent: true)
                    Text(shown.risk.meaning)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if advice.showsOutdatedAnswer {
                    Label(advice.builtIn == nil
                          ? "This risk comes from an earlier AI answer, given before the item changed. No built-in rule covers this item, so the earlier answer's higher risk is kept. Ask again for a current answer."
                          : "This risk comes from an earlier AI answer, given before the item changed. It is kept because it is higher than what the built-in rules say. Ask again for a current answer.",
                          systemImage: "clock.arrow.circlepath")
                        .font(.callout)
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 6).fill(.orange.opacity(0.12)))
                }
                if advice.sourcesDisagree {
                    Label("The built-in rule and the AI answer disagree. The higher risk is shown; both reasons are below.", systemImage: "arrow.left.arrow.right")
                        .font(.callout)
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 6).fill(.orange.opacity(0.12)))
                }
            } else {
                Label("No built-in rule covers this item.", systemImage: "questionmark.circle")
                    .foregroundStyle(.secondary)
            }

            if let builtIn = advice.builtIn {
                BuiltInSection(advice: builtIn)
            }
            if let answer = advice.answer {
                AnswerSection(verdict: answer, outdatedSubject: advice.answerOutdated ? advice.answeredSubject : nil,
                              stillRaisesRisk: advice.showsOutdatedAnswer)
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .move(edge: .top)))
            }

            AskSection(advisor: advisor, rows: [row], categoryName: categoryName)

            Text("Storage Council never calls an item safe to delete. Removing anything is your decision.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: advice)
    }
}

private struct BuiltInSection: View {
    let advice: BuiltInAdvice

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                Text(advice.verdict.reason)
                    .fixedSize(horizontal: false, vertical: true)
                LabeledContent("Getting it back", value: advice.recovery.title)
                if let owner = advice.owner {
                    LabeledContent("Used by", value: owner)
                }
                if let note = advice.runningNote {
                    Label(note, systemImage: "play.circle")
                        .foregroundStyle(.orange)
                }
                SourceLine(source: advice.verdict.source, risk: advice.verdict.risk)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Label("Built-in rule", systemImage: "checklist")
        }
    }
}

private struct AnswerSection: View {
    let verdict: AdviceVerdict
    /// Set when the item changed after it was asked about.
    var outdatedSubject: AdviceSubject?
    var stillRaisesRisk = false

    private var providerName: String {
        if case .provider(let name, _, _) = verdict.source { return name }
        return "The provider"
    }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                if let asked = outdatedSubject {
                    Label("Asked before the item changed, when it was \(asked.isFolder ? "a folder" : "a file") of \(formatted(asked.sizeBytes)). \(stillRaisesRisk ? "Its higher risk is still shown." : "Its risk is not used.") Ask again for a current answer.", systemImage: "clock.arrow.circlepath")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
                // The provider's own words, marked as such.
                Text("“\(verdict.reason)”")
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("\(providerName) says: \(verdict.reason)")
                if let confidence = verdict.confidence {
                    LabeledContent("Confidence", value: confidence.rawValue.capitalized)
                }
                SourceLine(source: verdict.source, risk: verdict.risk)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(outdatedSubject == nil ? 1 : 0.6)
        } label: {
            Label(outdatedSubject == nil ? "AI answer" : "Earlier AI answer", systemImage: "sparkles")
        }
    }
}

private struct SourceLine: View {
    let source: AdviceVerdict.Source
    let risk: AdviceRisk

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            RiskBadge(risk: risk)
                .font(.caption)
        }
    }

    private var text: String {
        switch source {
        case .builtInRule(let id, let title): "Rule: \(title) (\(id))"
        case .provider(let name, let model, let date): "\(name), \(model), \(date.formatted(date: .abbreviated, time: .shortened))"
        }
    }
}

private struct SelectionAdvice: View {
    let advisor: AdvisorModel
    let rows: [ItemRow]
    let categoryName: String

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("^[\(rows.count) item](inflect: true) selected")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(rows) { row in
                    HStack {
                        Text(row.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        RiskBadge(risk: advisor.advice[row.id]?.shown?.risk, highlighted: advisor.justAnswered.contains(row.id))
                            .font(.caption)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            AskSection(advisor: advisor, rows: rows, categoryName: categoryName)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The Ask AI button with its waiting, error and missing key states.
private struct AskSection: View {
    let advisor: AdvisorModel
    let rows: [ItemRow]
    let categoryName: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isAsking: Bool { rows.contains { advisor.asking.contains($0.id) } }
    private var failure: String? { rows.lazy.compactMap { advisor.failures[$0.id] }.first }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let provider = advisor.selectedProvider {
                if isAsking {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Waiting for \(provider.name)…")
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Waiting for \(provider.name)")
                } else if advisor.keyStatus[provider.id] == .missing {
                    Text("To ask \(provider.name), add an API key in Settings.")
                        .foregroundStyle(.secondary)
                    SettingsLink { Text("Open Settings…") }
                } else {
                    Button(rows.count == 1 ? "Ask \(provider.name)…" : "Ask \(provider.name) About ^[\(rows.count) Item](inflect: true)…", systemImage: "sparkles") {
                        advisor.prepareRequest(for: rows.map { $0.subject(categoryName: categoryName) })
                    }
                    .help("Shows exactly what would be sent. Nothing is sent until you press Send.")
                    if let failure {
                        Label(failure, systemImage: "exclamationmark.triangle")
                            .font(.callout)
                            .foregroundStyle(.red)
                    }
                }
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: isAsking)
    }
}

extension ItemRow {
    func subject(categoryName: String) -> AdviceSubject {
        Self.subject(for: item, categoryName: categoryName)
    }
}
