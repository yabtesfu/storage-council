import SwiftUI

/// Shows a prepared request before anything leaves the Mac: the provider,
/// the model, the rows, the instruction text and the exact text sent.
/// Nothing is sent until the user presses Send.
struct SendConfirmationSheet: View {
    let advisor: AdvisorModel
    let request: AdviceRequestPreview
    @State var showsExactText = false
    @State private var showsExcluded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isSending: Bool { advisor.sendState == .sending }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Send to \(request.provider.name)?")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text(subtitle)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                GridRow {
                    Text("Provider").foregroundStyle(.secondary)
                    Text(request.provider.name)
                }
                .accessibilityElement(children: .combine)
                GridRow {
                    Text("Model").foregroundStyle(.secondary)
                    Text(request.model).monospaced().textSelection(.enabled)
                }
                .accessibilityElement(children: .combine)
                GridRow {
                    Text("Items").foregroundStyle(.secondary)
                    Text("^[\(request.rows.count) item](inflect: true) to send, ^[\(request.excluded.count) item](inflect: true) kept on this Mac")
                }
                .accessibilityElement(children: .combine)
            }

            if request.isEmpty {
                Label("Every selected item stays on this Mac, so there is nothing to send. The reasons are listed below. Built-in rules still judge these items.", systemImage: "lock")
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(.secondary.opacity(0.12)))
            } else {
                Table(request.rows) {
                    TableColumn("Name and path as sent") { row in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(row.name).lineLimit(1).truncationMode(.middle)
                            Text(row.path)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .padding(.vertical, 2)
                        .help(row.path)
                    }
                    TableColumn("Type") { row in
                        Text(row.isFolder ? "Folder" : "File")
                    }
                    .width(48)
                    TableColumn("Size") { row in
                        Text(formatted(row.sizeBytes)).monospacedDigit()
                    }
                    .width(66)
                    TableColumn("Modified") { row in
                        Text(row.modified?.formatted(date: .abbreviated, time: .omitted) ?? "Not sent")
                            .foregroundStyle(row.modified == nil ? .tertiary : .primary)
                    }
                    .width(88)
                    TableColumn("Created") { row in
                        Text(row.created?.formatted(date: .abbreviated, time: .omitted) ?? "Not sent")
                            .foregroundStyle(row.created == nil ? .tertiary : .primary)
                    }
                    .width(88)
                }
                .alternatingRowBackgrounds(.disabled)
                // As tall as its rows, up to five; more rows scroll.
                .frame(height: 34 + CGFloat(min(request.rows.count, 5)) * 42)
            }

            if request.isEmpty {
                // The list explains why nothing can be sent, so it is not collapsible.
                VStack(alignment: .leading, spacing: 4) {
                    Text("Kept on this Mac").font(.headline)
                    excludedList
                }
            } else if !request.excluded.isEmpty {
                DisclosureGroup("Kept on this Mac (^[\(request.excluded.count) item](inflect: true))", isExpanded: $showsExcluded) {
                    excludedList.padding(.top, 4)
                }
            }

            if !request.isEmpty {
                DisclosureGroup("Exact text sent", isExpanded: $showsExactText) {
                    VStack(alignment: .leading, spacing: 8) {
                        SentText(title: "Instruction", text: request.instruction, height: 110)
                        SentText(title: "Rows", text: request.serializedRows, height: 90)
                    }
                    .padding(.top, 4)
                }
            }

            if case .failed(let message) = advisor.sendState {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button(isSending ? "Stop" : "Cancel", role: .cancel) { advisor.cancelRequest() }
                    .keyboardShortcut(.cancelAction)
                Button {
                    advisor.confirmSend(request.id)
                } label: {
                    HStack(spacing: 6) {
                        if isSending {
                            ProgressView().controlSize(.small)
                                .transition(reduceMotion ? .opacity : .scale.combined(with: .opacity))
                        }
                        Text(isSending ? "Sending…" : sendTitle)
                            .contentTransition(.opacity)
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(request.isEmpty || isSending)
                .accessibilityLabel(isSending ? "Sending" : sendTitle)
            }
            .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: isSending)
        }
        .padding(20)
        .frame(width: 640)
        .interactiveDismissDisabled(isSending)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: advisor.sendState)
    }

    private var excludedList: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(request.excluded) { item in
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: "lock.fill").foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(item.reason).foregroundStyle(.secondary)
                }
                .font(.callout)
                .accessibilityElement(children: .combine)
            }
        }
    }

    /// Only the idle state can promise that nothing was sent: a failed
    /// attempt may have reached the provider.
    private var subtitle: String {
        switch advisor.sendState {
        case .idle:
            "Nothing has been sent yet. Send shares only the text below (names, folder paths, sizes, types and dates), the model name, this app's name, technical settings such as the reply length limit, and your API key. File contents are never sent."
        case .sending:
            "Sending the text below to \(request.provider.name). Stop stops waiting for the answer; the text may already have reached \(request.provider.name)."
        case .failed:
            "The last attempt did not complete. Send Again sends the same request."
        }
    }

    private var sendTitle: String {
        if case .failed = advisor.sendState { return "Send Again" }
        return "Send"
    }
}

/// One part of the request, verbatim and selectable.
private struct SentText: View {
    let title: String
    let text: String
    let height: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ScrollView {
                Text(text)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .frame(height: height)
            .background(RoundedRectangle(cornerRadius: 6).fill(.background.secondary))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}
