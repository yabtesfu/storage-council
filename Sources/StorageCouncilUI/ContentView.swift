import AppKit
import StorageCouncilCore
import SwiftUI

public struct ContentView: View {
    @Bindable var model: ScanModel
    @State private var showsAdvice = true

    public init(model: ScanModel) {
        self.model = model
    }

    public var body: some View {
        NavigationSplitView {
            Sidebar(model: model)
                .navigationSplitViewColumnWidth(min: 240, ideal: 280)
        } detail: {
            Detail(model: model)
                .inspector(isPresented: model.advisor == nil ? .constant(false) : $showsAdvice) {
                    if let advisor = model.advisor {
                        SelectionInspector(model: model, advisor: advisor)
                    }
                }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if model.isScanning {
                    Button("Stop", systemImage: "stop.fill") { model.cancelScan() }
                        .help("Stop the scan. Nothing on disk changes either way.")
                } else {
                    Button(model.result == nil ? "Scan" : "Scan Again", systemImage: "arrow.clockwise") { model.startScan() }
                        .help("Measure the files on this Mac. Scanning only reads file information.")
                }
            }
            if model.cleanup != nil {
                ToolbarItem(placement: .primaryAction) {
                    MoveToTrashButton(model: model)
                }
            }
            if model.advisor != nil {
                ToolbarItem(placement: .primaryAction) {
                    Button(showsAdvice ? "Hide Advice" : "Show Advice", systemImage: "sidebar.trailing") { showsAdvice.toggle() }
                        .help("Show or hide what the selected items are and what removing them would cost.")
                }
            }
        }
        .modifier(AdvisorPresentation(advisor: model.advisor))
        .modifier(CleanupPresentation(cleanup: model.cleanup, advisor: model.advisor))
        .task {
            await model.refreshCapacity()
        }
        .task { await model.advisor?.refreshKeyStatus() }
    }
}

/// Reads the selection in its own body, so a selection change redraws the
/// inspector and not the whole window.
private struct SelectionInspector: View {
    let model: ScanModel
    let advisor: AdvisorModel

    private var rows: [ItemRow] { model.itemRows.filter { model.selectedItems.contains($0.id) } }
    private var categoryName: String { model.selectedCategory?.title ?? "" }

    var body: some View {
        AdviceInspector(advisor: advisor, rows: rows, categoryName: categoryName)
            .onAppear(perform: refresh)
            .onChange(of: model.selectedItems) { refresh() }
            // The advice says whether the app that owns an item is running.
            // The launch and quit notifications skip apps without a Dock
            // icon, such as Docker; this list includes them.
            .onReceive(NSWorkspace.shared.publisher(for: \.runningApplications, options: [.new])) { _ in refresh() }
    }

    private func refresh() {
        advisor.refreshBuiltIn(rows.map { $0.subject(categoryName: categoryName) })
    }
}

/// Reads the selection in its own body, like `SelectionInspector`.
private struct MoveToTrashButton: View {
    let model: ScanModel

    var body: some View {
        Button("Move to Trash…", systemImage: "trash") { model.startCleanup(model.selectedItems) }
            .keyboardShortcut(.delete, modifiers: .command)
            .disabled(model.selectedItems.isEmpty || model.isScanning)
            .help("Check the selected items and confirm before anything moves to the Trash.")
    }
}

/// The cleanup sheet, from checking the selection to the result.
private struct CleanupPresentation: ViewModifier {
    let cleanup: CleanupModel?
    let advisor: AdvisorModel?

    func body(content: Content) -> some View {
        if let cleanup {
            content
                .sheet(isPresented: Binding(get: { cleanup.stage != nil }, set: { if !$0 { cleanup.dismiss() } })) {
                    CleanupSheet(cleanup: cleanup) { advisor?.advice[$0]?.shown?.risk }
                }
        } else {
            content
        }
    }
}

/// The confirmation sheet and the alert for a request that could not be prepared.
private struct AdvisorPresentation: ViewModifier {
    let advisor: AdvisorModel?

    func body(content: Content) -> some View {
        if let advisor {
            content
                .sheet(item: Binding(get: { advisor.pendingRequest }, set: { if $0 == nil { advisor.cancelRequest() } })) { request in
                    SendConfirmationSheet(advisor: advisor, request: request)
                }
                .alert(
                    "The request was not prepared",
                    isPresented: Binding(get: { advisor.prepareFailure != nil }, set: { if !$0 { advisor.prepareFailure = nil } })
                ) {
                    Button("OK") {}
                } message: {
                    Text(advisor.prepareFailure ?? "")
                }
        } else {
            content
        }
    }
}

private struct Sidebar: View {
    @Bindable var model: ScanModel

    var body: some View {
        List(selection: $model.selectedCategory) {
            Section {
                CapacitySummary(capacity: model.capacity, error: model.capacityError)
            }
            if !model.categoryRows.isEmpty {
                Section("By type") {
                    ForEach(model.categoryRows) { row in
                        CategoryRowView(row: row)
                            .tag(row.category)
                    }
                }
            }
            let unmeasured = model.unmeasured
            if !unmeasured.isEmpty {
                Section {
                    if unmeasured.protectedByMacOS > 0 {
                        ProtectedItemsRow(count: unmeasured.protectedByMacOS)
                    }
                    if unmeasured.unreadable > 0 {
                        Label("^[\(unmeasured.unreadable) item](inflect: true) could not be read", systemImage: "exclamationmark.triangle")
                            .unmeasuredStyle()
                            .help("File permissions did not allow these items to be read, they disappeared during the scan, or reading them failed. Their size is not included.")
                    }
                    if unmeasured.cloudOnly > 0 {
                        Label("^[\(unmeasured.cloudOnly) iCloud folder](inflect: true) not measured", systemImage: "icloud")
                            .unmeasuredStyle()
                            .help("These folders are kept in iCloud and not downloaded to this Mac. Listing them would download them, so the scan skips them.")
                    }
                }
            }
        }
    }
}

/// Explains Full Disk Access after a scan in which macOS refused to read
/// items. It appears only then because the app cannot tell whether it has
/// Full Disk Access without reading a protected file.
private struct ProtectedItemsRow: View {
    let count: Int
    @State private var showsExplanation = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text("^[\(count) item](inflect: true) protected by macOS")
                    .unmeasuredStyle()
                Button("About Full Disk Access…") { showsExplanation = true }
                    .buttonStyle(.link)
                    .font(.footnote)
                    .popover(isPresented: $showsExplanation, arrowEdge: .trailing) {
                        explanation
                    }
            }
        } icon: {
            Image(systemName: "lock")
                .unmeasuredStyle()
        }
        .help("macOS privacy settings or System Integrity Protection did not allow these items to be read. Their size is not included.")
    }

    private var explanation: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Full Disk Access")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            // Avoids pronouns that would have to agree with the count.
            Text("macOS did not allow Storage Council to read ^[\(count) item](inflect: true). Sizes of protected items are not included in the totals.")
            Text("Full Disk Access lets Storage Council read items kept private by macOS privacy settings. Items protected by System Integrity Protection stay unreadable either way.")
            Text("To turn on Full Disk Access, open Privacy & Security, choose Full Disk Access and turn on Storage Council. If it is not listed, add it with the + button. If macOS asks, quit and reopen Storage Council. Then scan again. Storage Council never changes this setting itself.")
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Open Privacy & Security") {
                    openURL(FullDiskAccess.settingsURL)
                    showsExplanation = false
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .font(.callout)
        .padding()
        .frame(width: 340)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private extension View {
    /// The quiet style of the lines about items a scan could not measure.
    /// Applied per line, not to the section, so the Full Disk Access link
    /// and its popover keep their own colors.
    func unmeasuredStyle() -> some View {
        font(.footnote).foregroundStyle(.secondary)
    }
}

private struct CapacitySummary: View {
    let capacity: VolumeCapacity?
    let error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let capacity {
                let available = capacity.availableForImportantUsage ?? capacity.available
                let used = max(capacity.total - available, 0)
                Text(capacity.volumeName)
                    .font(.headline)
                Gauge(value: Double(used), in: 0...Double(max(capacity.total, 1))) {
                    EmptyView()
                }
                .gaugeStyle(.linearCapacity)
                .tint(Double(available) / Double(max(capacity.total, 1)) < 0.1 ? .red : .accentColor)
                .accessibilityLabel("Disk space used")
                .accessibilityValue("\(formatted(used)) of \(formatted(capacity.total))")
                Text("\(formatted(available)) available of \(formatted(capacity.total))")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else if let error {
                Text("Could not read disk capacity: \(error)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Reading disk capacity")
            }
        }
        .padding(.vertical, 4)
    }
}

private struct CategoryRowView: View {
    let row: CategoryRow

    var body: some View {
        HStack {
            Label(row.category.title, systemImage: row.category.symbolName)
            Spacer()
            Text(formatted(row.size.allocatedSize))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct Detail: View {
    @Bindable var model: ScanModel

    /// Shown above an older result when the latest scan did not replace it,
    /// or when items moved to the Trash since it was scanned.
    private var staleResultNotice: String? {
        let moved = model.movedItems.isEmpty ? nil : "Items moved to the Trash are hidden. Sizes and totals are from before they moved. Scan again to update them."
        let stale: String? = switch model.phase {
        case .cancelled: "The last scan was stopped. These results are from the scan before it."
        case .failed(let message): "The last scan did not finish (\(message)). These results are from the scan before it."
        default: nil
        }
        let notices = [stale, moved].compactMap(\.self)
        return notices.isEmpty ? nil : notices.joined(separator: " ")
    }

    var body: some View {
        switch model.phase {
        case .scanning:
            ScanningView(progress: model.progress)
        case .failed(let message) where model.result == nil:
            ContentUnavailableView("The scan did not finish", systemImage: "exclamationmark.triangle", description: Text(message))
        default:
            if let result = model.result {
                VStack(spacing: 0) {
                    if let notice = staleResultNotice {
                        Label(notice, systemImage: "info.circle")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal)
                            .padding(.top, 8)
                    }
                    if let category = model.selectedCategory {
                        CategoryDetail(category: category, result: result, rows: model.itemRows, selection: $model.selectedItems, sortOrder: $model.itemSortOrder,
                                       advisor: model.advisor, riskSummary: model.riskSummary,
                                       onMoveToTrash: model.cleanup == nil ? nil : { model.startCleanup($0) })
                    } else {
                        ContentUnavailableView("Select a type", systemImage: "sidebar.left")
                    }
                }
            } else {
                ContentUnavailableView {
                    Label("Not scanned yet", systemImage: "internaldrive")
                } description: {
                    Text("Storage Council measures the files on this Mac and sorts them by type. Scanning only reads file information. It never changes or removes anything.")
                } actions: {
                    Button("Scan") { model.startScan() }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
    }
}

struct ScanningView: View {
    let progress: ScanProgress?

    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
                .accessibilityLabel("Scanning")
            if let progress {
                Text("\(progress.filesFound.formatted()) files, \(formatted(progress.allocatedSizeFound))")
                    .monospacedDigit()
                Text(progress.currentDirectory.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 480)
            } else {
                Text("Starting…")
            }
        }
        .padding()
    }
}

struct CategoryDetail: View {
    let category: FileCategory
    let result: ScanResult
    let rows: [ItemRow]
    @Binding var selection: Set<URL>
    @Binding var sortOrder: [KeyPathComparator<ItemRow>]
    /// `nil` hides the risk column and the summary.
    var advisor: AdvisorModel? = nil
    var riskSummary = RiskSummary()
    /// `nil` leaves Move to Trash out of the context menu.
    var onMoveToTrash: ((Set<URL>) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(category.title)
                        .font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    if let total = result.categories[category] {
                        Text(formatted(total.allocatedSize)).font(.title2).monospacedDigit()
                    }
                }
                // No fixedSize here: the split view measures this column at a
                // very narrow width, and a fixed vertical size would turn the
                // wrapped text into a window taller than the screen.
                Text(category.explanation)
                    .foregroundStyle(.secondary)
                if advisor != nil, riskSummary.hasJudgedItems {
                    RiskSummaryBar(summary: riskSummary)
                        .padding(.top, 6)
                        .help("Sizes of the items listed below, by the risk of removing them. No group is safe to remove as a whole.")
                }
            }
            .padding()

            Table(rows, selection: $selection, sortOrder: $sortOrder) {
                TableColumn("Name", value: \.name) { row in
                    Label {
                        Text(row.name)
                    } icon: {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: row.item.url.path))
                            .resizable()
                            .frame(width: 16, height: 16)
                            .accessibilityHidden(true)
                    }
                    .help(row.item.url.path)
                }
                if let advisor {
                    TableColumn("Risk if Removed", value: \.riskRank) { row in
                        RiskBadge(risk: row.risk, highlighted: advisor.justAnswered.contains(row.id))
                    }
                    .width(min: 96, ideal: 116, max: 150)
                }
                TableColumn("Size", value: \.size) { row in
                    Text(formatted(row.size)).monospacedDigit()
                }
                .width(min: 70, ideal: 90, max: 120)
                TableColumn("Location", value: \.location) { row in
                    Text(row.location)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .contextMenu(forSelectionType: ItemRow.ID.self) { selection in
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting(Array(selection))
                }
                .disabled(selection.isEmpty)
                if let onMoveToTrash {
                    Divider()
                    Button("Move to Trash…") { onMoveToTrash(selection) }
                        .disabled(selection.isEmpty)
                }
            } primaryAction: { selection in
                NSWorkspace.shared.activateFileViewerSelecting(Array(selection))
            }
        }
        .navigationTitle(category.title)
    }
}

func formatted(_ bytes: Int64) -> String {
    bytes.formatted(.byteCount(style: .file))
}

extension FileCategory {
    /// An SF Symbol for the sidebar.
    var symbolName: String {
        switch self {
        case .apps: "app.badge"
        case .videos: "film"
        case .images: "photo"
        case .audio: "music.note"
        case .documents: "doc.text"
        case .archives: "archivebox"
        case .diskImages: "externaldrive"
        case .developerFiles: "hammer"
        case .aiModels: "cpu"
        case .logs: "list.bullet.rectangle"
        case .caches: "clock.arrow.circlepath"
        case .appData: "folder.badge.gearshape"
        case .systemFiles: "gearshape"
        case .other: "questionmark.folder"
        }
    }
}
