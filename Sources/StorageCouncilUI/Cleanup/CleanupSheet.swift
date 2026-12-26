import AppKit
import SwiftUI

/// The cleanup sheet: checking, confirmation, moving and the result.
struct CleanupSheet: View {
    @Bindable var cleanup: CleanupModel
    /// The risk the advisor shows for a scan URL, if any.
    var risk: (URL) -> AdviceRisk? = { _ in nil }

    var body: some View {
        Group {
            switch cleanup.stage {
            case .checking:
                ProgressStage(title: "Checking the selected items…", detail: "Nothing changes on disk while they are checked.", onCancel: cleanup.dismiss)
            case .confirming(let proposal):
                ConfirmationStage(cleanup: cleanup, proposal: proposal, risk: risk)
            case .moving:
                ProgressStage(title: "Moving to the Trash…", detail: "Each item is checked again just before it moves.", onCancel: nil)
            case .finished(let summary):
                ResultStage(summary: summary, onDone: cleanup.dismiss)
            case nil:
                EmptyView()
            }
        }
        .frame(width: 560)
        .interactiveDismissDisabled(cleanup.isBusy)
    }
}

struct ProgressStage: View {
    let title: String
    let detail: String
    let onCancel: (() -> Void)?

    var body: some View {
        VStack(spacing: 12) {
            // The title below names the work; the spinner adds nothing to read.
            ProgressView()
                .accessibilityHidden(true)
            Text(title).font(.headline)
            Text(detail)
                .foregroundStyle(.secondary)
            if let onCancel {
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(maxWidth: .infinity)
    }
}

struct ConfirmationStage: View {
    @Bindable var cleanup: CleanupModel
    let proposal: CleanupProposal
    let risk: (URL) -> AdviceRisk?

    private var checked: [CleanupProposal.Entry] {
        proposal.entries.filter { cleanup.included.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(proposal.entries.isEmpty ? "These items cannot be moved" : "Move to the Trash?")
                    .font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                if !proposal.entries.isEmpty {
                    Text("Uncheck anything you want to keep. You can put items back from the Trash in Finder until you empty it. Storage Council never empties the Trash.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !proposal.entries.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(proposal.entries) { entry in
                            EntryRow(entry: entry, risk: risk(entry.id), isOn: binding(for: entry))
                        }
                    }
                    .padding(.vertical, 4)
                }
                .frame(maxHeight: 240)
                .fixedSize(horizontal: false, vertical: true)

                let total = checked.reduce(Int64(0)) { $0 + $1.item.allocatedSize }
                Text("^[\(checked.count) item](inflect: true) checked, \(formatted(total)) on disk")
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            if !proposal.nested.isEmpty {
                NestedList(nested: proposal.nested, included: cleanup.included)
            }

            if !proposal.refusals.isEmpty {
                RefusalList(proposal: proposal, close: cleanup.dismiss)
            }

            HStack {
                Spacer()
                if proposal.entries.isEmpty {
                    Button("OK", action: cleanup.dismiss)
                        .keyboardShortcut(.defaultAction)
                } else {
                    // Return cancels: moving needs a deliberate click.
                    Button("Cancel", action: cleanup.dismiss)
                        .keyboardShortcut(.defaultAction)
                    Button("Move to Trash", role: .destructive, action: cleanup.confirmMove)
                        .disabled(checked.isEmpty)
                        .help("Move the checked items to the Trash. You can put them back from the Trash in Finder.")
                }
            }
        }
        .padding(20)
        .onExitCommand(perform: cleanup.dismiss)
    }

    private func binding(for entry: CleanupProposal.Entry) -> Binding<Bool> {
        Binding(
            get: { cleanup.included.contains(entry.id) },
            set: { isOn in
                if isOn { cleanup.included.insert(entry.id) } else { cleanup.included.remove(entry.id) }
            })
    }
}

private struct EntryRow: View {
    let entry: CleanupProposal.Entry
    let risk: AdviceRisk?
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.candidate.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(entry.candidate.location)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                if let risk {
                    RiskBadge(risk: risk, highlighted: false)
                }
                Text(formatted(entry.item.allocatedSize))
                    .monospacedDigit()
            }
        }
        .toggleStyle(.checkbox)
        .help(entry.candidate.url.path)
    }
}

private struct NestedList: View {
    let nested: [CleanupProposal.Nested]
    let included: Set<URL>

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("^[\(nested.count) item](inflect: true) inside a selected folder")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(nested) { item in
                        ReasonRow(name: item.candidate.name, url: item.candidate.url, reason: item.explanation(included: included))
                    }
                }
            }
            .frame(maxHeight: 100)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct RefusalList: View {
    let proposal: CleanupProposal
    let close: () -> Void
    @Environment(SettingsPresenter.self) private var settings: SettingsPresenter?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // With nothing offered, the sheet's title already says this.
            if !proposal.entries.isEmpty {
                Text("^[\(proposal.refusals.count) item](inflect: true) will not be moved")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(proposal.refusals) { refusal in
                        ReasonRow(name: refusal.candidate.name, url: refusal.candidate.url, reason: refusal.explanation)
                    }
                }
            }
            .frame(maxHeight: 140)
            .fixedSize(horizontal: false, vertical: true)
            if proposal.refusesIneligibleItems {
                HStack(spacing: 4) {
                    Text("You allow folders in Settings, which closes this check.")
                        .foregroundStyle(.secondary)
                    if let settings {
                        Button("Choose Folders…") {
                            // Settings follows once this sheet has closed.
                            settings.show(.cleanup)
                            close()
                        }
                        .buttonStyle(.link)
                    }
                }
                .font(.callout)
            }
        }
    }
}

private struct ReasonRow: View {
    let name: String
    let url: URL
    let reason: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(name)
                .lineLimit(1)
                .truncationMode(.middle)
            Text(reason)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .help(url.path)
        .accessibilityElement(children: .combine)
    }
}

struct ResultStage: View {
    let summary: CleanupSummary
    let onDone: () -> Void

    private var headline: String {
        summary.moved.isEmpty ? "Nothing was moved to the Trash" : "Moved \(formatted(summary.movedBytes)) to the Trash"
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: summary.moved.isEmpty ? "exclamationmark.triangle" : "trash")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                    .symbolEffect(.bounce, value: reduceMotion ? false : appeared)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(headline)
                        .font(.title3.bold())
                        .accessibilityAddTraits(.isHeader)
                    if !summary.moved.isEmpty {
                        Text("^[\(summary.moved.count) item](inflect: true) moved. The space becomes available when you empty the Trash in Finder.")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if !summary.failures.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("^[\(summary.failures.count) item](inflect: true) not moved")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(summary.failures) { failure in
                                ReasonRow(name: failure.candidate.name, url: failure.candidate.url, reason: failure.explanation)
                            }
                        }
                    }
                    .frame(maxHeight: 160)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack {
                if !summary.destinations.isEmpty {
                    Button("Show in Trash") {
                        NSWorkspace.shared.activateFileViewerSelecting(summary.destinations)
                    }
                    .help("Open the Trash in Finder with the moved items selected.")
                }
                Spacer()
                Button("Done", action: onDone)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .onExitCommand(perform: onDone)
        .onAppear {
            appeared = true
            AccessibilityNotification.Announcement(headline).post()
        }
    }
}
