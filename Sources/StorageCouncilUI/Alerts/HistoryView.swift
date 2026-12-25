import SwiftUI

/// Past scans, newest first, with the change since the scan before each one.
public struct HistoryView: View {
    let history: HistoryModel
    @State private var selection: Date?

    public init(history: HistoryModel) {
        self.init(history: history, selection: nil)
    }

    init(history: HistoryModel, selection: Date?) {
        self.history = history
        _selection = State(initialValue: selection)
    }

    public var body: some View {
        let rows = history.rows
        VStack(spacing: 0) {
            if let failure = history.loadFailure {
                Notice(text: failure, systemImage: "exclamationmark.triangle")
            }
            if let failure = history.saveFailure {
                Notice(text: "The last scan was not added to the history: \(failure)", systemImage: "exclamationmark.triangle")
            }
            if history.damagedCopy != nil {
                Notice(text: "The history file was damaged, so a new one was started. A copy of the damaged file is kept in the same folder.", systemImage: "info.circle")
            }
            if rows.isEmpty {
                ContentUnavailableView(
                    "No scans yet", systemImage: "clock.arrow.circlepath",
                    description: Text("Each finished scan is added here and kept for a year."))
            } else {
                HSplitView {
                    Table(rows, selection: $selection) {
                        TableColumn("Date") { row in
                            Text(row.record.date.formatted(date: .numeric, time: .shortened))
                                .help(row.record.date.formatted(date: .complete, time: .shortened))
                        }
                        .width(min: 120, ideal: 130)
                        TableColumn("On Disk") { row in
                            Text(formatted(row.size)).monospacedDigit()
                        }
                        .width(min: 70, ideal: 80)
                        TableColumn("Change") { row in
                            ChangeText(change: row.change)
                        }
                        .width(min: 80, ideal: 90)
                        TableColumn("Files") { row in
                            Text(row.record.totals.fileCount.formatted()).monospacedDigit()
                        }
                        .width(min: 70, ideal: 90)
                    }
                    .frame(minWidth: 440, idealWidth: 480)

                    CategoryChanges(row: rows.first { $0.id == selection })
                        .frame(minWidth: 220, idealWidth: 260)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("Scan History")
        .task {
            await history.load()
            // Opens on the newest scan, so its changes by type show at once.
            if selection == nil { selection = history.rows.first?.id }
        }
    }
}

private struct Notice: View {
    let text: String
    let systemImage: String

    var body: some View {
        Label(text, systemImage: systemImage)
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal)
            .padding(.vertical, 8)
    }
}

private struct ChangeText: View {
    let change: Int64?

    var body: some View {
        if let change {
            Text(formattedChange(change))
                .monospacedDigit()
                .foregroundStyle(change > 0 ? .primary : .secondary)
        } else {
            Text("First scan")
                .foregroundStyle(.secondary)
        }
    }
}

private struct CategoryChanges: View {
    let row: HistoryRow?

    var body: some View {
        if let row {
            List {
                Section {
                    ForEach(row.categoryChanges) { change in
                        HStack {
                            Text(change.title)
                            Spacer()
                            VStack(alignment: .trailing, spacing: 1) {
                                Text(formatted(change.size)).monospacedDigit()
                                if let delta = change.change {
                                    Text(formattedChange(delta))
                                        .font(.caption)
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                } header: {
                    Text(row.previous == nil ? "By type" : "By type, change since the scan before")
                }
            }
        } else {
            ContentUnavailableView("Select a scan", systemImage: "list.bullet",
                                   description: Text("See how each type of file changed."))
        }
    }
}
