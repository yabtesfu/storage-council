import AppKit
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
                // The panel is closed without a selection; this shows only
                // while it slides away.
                Color.clear
            case 1:
                ScrollView { SingleItemAdvice(advisor: advisor, row: rows[0], categoryName: categoryName).padding(18) }
            default:
                ScrollView { SelectionAdvice(advisor: advisor, rows: rows, categoryName: categoryName).padding(18) }
            }
        }
        .inspectorColumnWidth(min: 270, ideal: 290, max: 340)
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
            HStack(alignment: .top, spacing: 12) {
                FileIcon(url: row.item.url, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.name)
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                        .textSelection(.enabled)
                    Text("\(row.item.kind == .folder ? "Folder" : "File"), \(formatted(row.size))")
                        .foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(row.location)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([row.item.url]) }
            }

            Divider()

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
                        .noteStyle()
                }
                if advice.sourcesDisagree {
                    Label("The built-in rule and the AI answer disagree. The higher risk is shown; both reasons are below.", systemImage: "arrow.left.arrow.right")
                        .noteStyle()
                }
            } else {
                Label("No built-in rule covers this item.", systemImage: "questionmark.circle")
                    .foregroundStyle(.secondary)
            }

            if let builtIn = advice.builtIn {
                if let project = builtIn.project {
                    ProjectSection(project: project)
                }
                BuiltInSection(advice: builtIn)
            }
            if let answer = advice.answer {
                AnswerSection(verdict: answer, outdatedSubject: advice.answerOutdated ? advice.answeredSubject : nil,
                              stillRaisesRisk: advice.showsOutdatedAnswer)
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .move(edge: .top)))
            }

            AskSection(advisor: advisor, rows: [row], categoryName: categoryName)

            Divider()

            Text("Storage Council never calls an item safe to delete. Removing anything is your decision.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: advice)
    }
}

/// What the Mac's own files say about the project the item belongs to.
private struct ProjectSection: View {
    let project: AdviceProject

    var body: some View {
        AdviceSection(title: project.isActive() ? "Part of a project you used recently" : "Part of a project") {
            FactLine(name: "Project", value: project.name)
            FactLine(name: "GitHub", value: gitHub)
            if let date = project.lastActivity {
                FactLine(name: "Last Git activity", value: date.formatted(date: .long, time: .omitted))
            }
            FactLine(name: "Commits only on this Mac", value: unpushed)
        }
    }

    private var gitHub: String {
        switch project.isOnGitHub {
        case true?: "Connected to GitHub"
        case false?: "Not connected to GitHub"
        case nil: "Could not be checked"
        }
    }

    private var unpushed: String {
        switch project.mayHaveUnpushedCommits {
        case true?: "Some may not be pushed yet"
        case false?: "None found"
        case nil: "Could not be checked"
        }
    }
}

private struct BuiltInSection: View {
    let advice: BuiltInAdvice

    var body: some View {
        AdviceSection(title: "Built-in rule") {
                Text(advice.verdict.reason)
                    .fixedSize(horizontal: false, vertical: true)
                FactLine(name: "Getting it back", value: advice.recovery.title)
                if let owner = advice.owner {
                    FactLine(name: "Used by", value: owner)
                }
                if let note = advice.runningNote {
                    Label(note, systemImage: "play.circle")
                }
                SourceLine(source: advice.verdict.source, risk: advice.verdict.risk)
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
        AdviceSection(title: outdatedSubject == nil ? "AI answer" : "Earlier AI answer") {
                if let asked = outdatedSubject {
                    Label("Asked before the item changed, when it was \(asked.isFolder ? "a folder" : "a file") of \(formatted(asked.sizeBytes)). \(stillRaisesRisk ? "Its higher risk is still shown." : "Its risk is not used.") Ask again for a current answer.", systemImage: "clock.arrow.circlepath")
                        .noteStyle()
                }
                if let what = verdict.what {
                    Text(what)
                        .fontWeight(.medium)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // The provider's own words, marked as such.
                Text("“\(verdict.reason)”")
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("\(providerName) says: \(verdict.reason)")
                if let confidence = verdict.confidence {
                    FactLine(name: "Confidence", value: confidence.rawValue.capitalized)
                }
                SourceLine(source: verdict.source, risk: verdict.risk)
        }
    }
}

/// A titled part of the panel, set apart by space instead of a box.
private struct AdviceSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.callout.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A name over its value, so a long value wraps under it at full width.
private struct FactLine: View {
    let name: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(value).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

private extension View {
    func noteStyle() -> some View {
        font(.callout)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.6)))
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
                .help(detail)
            Spacer()
            RiskBadge(risk: risk)
                .font(.caption)
        }
    }

    private var text: String {
        switch source {
        case .builtInRule(_, let title): "Rule: \(title)"
        case .provider(let name, let model, let date): "\(name), \(model), \(date.formatted(date: .abbreviated, time: .shortened))"
        }
    }

    private var detail: String {
        if case .builtInRule(let id, _) = source { "Rule identifier: \(id)" } else { text }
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
    @Environment(SettingsPresenter.self) private var settings: SettingsPresenter?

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
                    if let settings {
                        Button("Add API Key…") { settings.show(.advisor) }
                    }
                } else {
                    Button(rows.count == 1 ? "Ask \(provider.name)…" : "Ask About ^[\(rows.count) Item](inflect: true)…", systemImage: "sparkles") {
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
