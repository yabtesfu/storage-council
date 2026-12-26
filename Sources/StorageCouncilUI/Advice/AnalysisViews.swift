import SwiftUI

/// Prepares one request about the largest items of every type.
struct AnalyzeButton: View {
    let model: ScanModel
    let advisor: AdvisorModel
    let settings: SettingsPresenter?

    private var needsKey: Bool { advisor.selectedProvider.map { advisor.keyStatus[$0.id] == .missing } ?? false }

    var body: some View {
        Button {
            if needsKey, let settings {
                settings.show(.advisor)
            } else {
                Task { await advisor.prepareAnalysis(for: model.analysisSubjects) }
            }
        } label: {
            Label("Analyze…", systemImage: "sparkles")
        }
        .labelStyle(.titleAndIcon)
        .disabled(model.result == nil || model.isScanning || advisor.isPreparingAnalysis || advisor.analysis?.isRunning == true)
        .help(needsKey
              ? "Add an API key in Settings to analyze your files with AI."
              : "Ask AI what the largest items of every type are. Shows exactly what would be sent. Nothing is sent until you press Send.")
    }
}

/// One line above the list about an analysis: its progress, then its outcome.
struct AnalysisStatus: View {
    let advisor: AdvisorModel
    /// The items listed now, read when the user asks about the rest.
    var subjects: () -> [AdviceSubject] = { [] }
    var canAskAboutTheRest = true

    var body: some View {
        if advisor.isPreparingAnalysis {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Preparing the request. Nothing has been sent.")
                Spacer()
            }
            .statusLineStyle()
            .accessibilityElement(children: .combine)
        } else if let analysis = advisor.analysis {
            HStack(spacing: 12) {
                if analysis.isRunning {
                    ProgressView(value: Double(analysis.answered + analysis.failed), total: Double(max(analysis.total, 1)))
                        .frame(width: 120)
                        .accessibilityLabel("Analysis progress")
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title(analysis)).monospacedDigit()
                        .help("Answers from \(analysis.providerName)")
                    if analysis.isRunning, analysis.waiting > 0 {
                        Text("Waiting: too many requests.").foregroundStyle(.secondary)
                            .help("\(analysis.providerName) asked for fewer requests. The same message is sent again after a wait.")
                    }
                    if let failure = analysis.failure {
                        Text(failure).foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                if analysis.isRunning {
                    Button("Stop") { advisor.stopAnalysis() }
                        .help("Sends nothing more. Answers that already arrived are kept.")
                } else {
                    if advisor.hasUnanswered {
                        Button("Ask About the Rest…") { Task { await advisor.prepareAnalysisOfTheRest(of: subjects()) } }
                            .disabled(!canAskAboutTheRest)
                            .help("Shows a new request for the items without an answer. Nothing is sent until you press Send.")
                    }
                    Button("Close", systemImage: "xmark") { advisor.dismissAnalysis() }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Close")
                }
            }
            .statusLineStyle()
        }
    }

    private func title(_ analysis: AdvisorModel.Analysis) -> LocalizedStringKey {
        let answered = "\(analysis.answered.formatted()) of \(analysis.total.formatted())"
        return switch analysis.phase {
        case .running: "\(answered) items answered"
        case .stopped: "Stopped. \(answered) items answered."
        case .finished: "Finished. \(answered) items answered."
        }
    }
}

private extension View {
    func statusLineStyle() -> some View {
        font(.callout)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.6)))
            .padding(.horizontal, 20)
            .padding(.top, 10)
    }
}

/// Says how many system files are left out of the list, and shows them on request.
struct SystemItemsLine: View {
    let count: Int
    @Binding var isShown: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "gearshape").accessibilityHidden(true)
            Text(isShown ? "^[\(count) system file](inflect: true) shown" : "^[\(count) system file](inflect: true) hidden")
                .help("Items in system folders such as System, Library and private. Some may belong to software you installed. Hiding them changes only this list and Analyze. The totals still count them.")
            Button(isShown ? "Hide" : "Show") { isShown.toggle() }
                .buttonStyle(.link)
                .accessibilityLabel(isShown ? "Hide system files" : "Show system files")
            Spacer()
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }
}

extension AdviceProject {
    /// The facts that are sent, as the send sheet lists them. Unknown ones are not sent.
    var summary: String {
        var facts = ["Project \(name)"]
        if let isOnGitHub { facts.append(isOnGitHub ? "on GitHub" : "not on GitHub") }
        if let lastActivity { facts.append("last Git activity \(lastActivity.formatted(date: .abbreviated, time: .omitted))") }
        if let mayHaveUnpushedCommits { facts.append(mayHaveUnpushedCommits ? "may have unpushed commits" : "no unpushed commits found") }
        return facts.joined(separator: ", ")
    }

    /// Whether the last Git activity is recent enough to call it current work.
    func isActive(at now: Date = Date()) -> Bool {
        lastActivity.map { now.timeIntervalSince($0) < 30 * 24 * 60 * 60 } ?? false
    }
}
