import AppKit
import StorageCouncilCore
import SwiftUI

public struct ContentView: View {
    let model: ScanModel
    let alerts: AlertsModel?
    let loginItem: LoginItemModel?
    let settings: SettingsPresenter?
    @State private var wantsAdvice = true

    /// Without `settings` the window offers no Settings.
    public init(model: ScanModel, alerts: AlertsModel? = nil, loginItem: LoginItemModel? = nil, settings: SettingsPresenter? = nil) {
        self.model = model
        self.alerts = alerts
        self.loginItem = loginItem
        self.settings = settings
    }

    public var body: some View {
        NavigationSplitView {
            Sidebar(model: model, settings: settings)
                .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 290)
        } detail: {
            Detail(model: model)
                .modifier(AdvicePanel(model: model, isWanted: $wantsAdvice))
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if model.isScanning {
                    Button("Stop", systemImage: "stop.fill") { model.cancelScan() }
                        .help("Stop the scan. Nothing on disk changes either way.")
                } else {
                    Button(model.result == nil ? "Scan" : "Scan Again", systemImage: "arrow.clockwise") { model.startScan() }
                        .help(model.result == nil ? "Scan this Mac. Scanning only reads file information." : "Scan again. Scanning only reads file information.")
                }
            }
            // Sets the scan button apart from the actions on selected items.
            ToolbarSpacer(.fixed, placement: .primaryAction)
            ToolbarItemGroup(placement: .primaryAction) {
                if let advisor = model.advisor { AnalyzeButton(model: model, advisor: advisor, settings: settings) }
                if model.cleanup != nil { MoveToTrashButton(model: model) }
                if model.advisor != nil { AdviceToggle(model: model, isWanted: $wantsAdvice) }
            }
        }
        .modifier(WindowSheets(model: model, alerts: alerts, loginItem: loginItem, settings: settings))
        .environment(settings)
        .task {
            await model.refreshCapacity()
        }
        .task { await model.advisor?.refreshKeyStatus() }
    }
}

/// The advice panel. It opens with a selection and closes without one, so
/// the list has the full width until there is something to explain. A
/// modifier reads the selection in its own body, so a selection change does
/// not redraw the whole window.
private struct AdvicePanel: ViewModifier {
    let model: ScanModel
    /// Whether the user wants the panel at all.
    @Binding var isWanted: Bool

    private var hasSelection: Bool { !model.selectedItems.isEmpty && !model.isScanning }

    func body(content: Content) -> some View {
        if let advisor = model.advisor {
            content.inspector(isPresented: Binding(
                get: { isWanted && hasSelection },
                // Closing for lack of a selection is not the user's choice.
                set: { if hasSelection { isWanted = $0 } })
            ) {
                SelectionInspector(model: model, advisor: advisor)
            }
        } else {
            content
        }
    }
}

/// Reads the selection in its own body, like `AdvicePanel`.
private struct AdviceToggle: View {
    let model: ScanModel
    @Binding var isWanted: Bool

    var body: some View {
        let isShown = isWanted && !model.selectedItems.isEmpty
        Button(isShown ? "Hide Details" : "Show Details", systemImage: "sidebar.trailing") { isWanted.toggle() }
            .disabled(model.selectedItems.isEmpty || model.isScanning)
            .help("Show or hide what the selected items are and what removing them would cost.")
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
        VStack(spacing: 0) {
            // Shown during a scan too: it holds the only button that stops an analysis.
            if let advisor = model.advisor {
                AnalysisStatus(advisor: advisor, subjects: { model.analysisSubjects }, canAskAboutTheRest: !model.isScanning)
            }
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .scanning:
            ScanningView(progress: model.progress, onStop: model.cancelScan)
        case .failed(let message) where model.result == nil:
            ContentUnavailableView {
                Label("The scan did not finish", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Scan Again") { model.startScan() }
            }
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
                                       onMoveToTrash: model.cleanup == nil ? nil : { model.startCleanup($0) },
                                       columns: $model.itemColumns,
                                       systemItemCount: model.systemItemCount, showsSystemItems: $model.showsSystemItems)
                    } else {
                        ContentUnavailableView("Select a type", systemImage: "sidebar.left")
                    }
                }
            } else {
                ContentUnavailableView {
                    VStack(spacing: 12) {
                        Image(nsImage: NSApplication.shared.applicationIconImage)
                            .resizable()
                            .frame(width: 96, height: 96)
                            .accessibilityHidden(true)
                        Text("See what uses your disk space")
                            .font(.title2.weight(.semibold))
                    }
                } description: {
                    Text("Storage Council measures the files on this Mac and sorts them by type. Scanning only reads file information. It never changes or removes anything.")
                } actions: {
                    Button("Scan This Mac") { model.startScan() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                }
            }
        }
    }
}

struct ScanningView: View {
    let progress: ScanProgress?
    /// `nil` leaves out the Stop button.
    var onStop: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 14) {
            ProgressView()
                .accessibilityLabel("Scanning")
            VStack(spacing: 4) {
                if let progress {
                    Text("\(formatted(progress.allocatedSizeFound)) in \(progress.filesFound.formatted()) files")
                        .font(.title2.weight(.semibold))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    Text(progress.currentDirectory.path)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else {
                    Text("Starting the scan…")
                        .font(.title2.weight(.semibold))
                    // Holds the line for the folder, so nothing jumps.
                    Text(" ").font(.callout).accessibilityHidden(true)
                }
            }
            // One width, so changing folder names do not move the text.
            .frame(width: 420)
            if let onStop {
                Button("Stop", action: onStop)
                    .help("Stop the scan. Nothing on disk changes either way.")
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
    /// Which columns show. The folder is under each name already, so its own
    /// column, for sorting by folder, is turned on from the header's menu.
    var columns: Binding<TableColumnCustomization<ItemRow>> = .constant(TableColumnCustomization())
    var systemItemCount = 0
    var showsSystemItems: Binding<Bool> = .constant(false)
    /// Whether the list is wide enough for "What It Is". Beside the details
    /// panel in a small window it would push the size and the risk out of
    /// view, and the panel says the same.
    @State private var hasRoomForWhat = false
    private nonisolated static let widthForWhat: CGFloat = 600

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    if let total = result.categories[category] {
                        Text("\(formatted(total.allocatedSize)) on disk")
                            .font(.title2.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                    }
                    Spacer()
                    // The list and the bar cover the largest items only.
                    if riskSummary.total > 0 {
                        Text("\(formatted(riskSummary.total)) listed below")
                            .foregroundStyle(.secondary)
                            .help("The list and the bar cover the largest items of this type.")
                    }
                }
                .monospacedDigit()
                .lineLimit(1)
                // Always two lines high: the text wraps when the details
                // panel opens, and the rows below must not move under the
                // pointer between the two clicks of a double click.
                // No fixedSize here: the split view measures this column at a
                // very narrow width, and a fixed vertical size would turn the
                // wrapped text into a window taller than the screen.
                Text(category.explanation)
                    .foregroundStyle(.secondary)
                    .lineLimit(2, reservesSpace: true)
                    .help(category.explanation)
                if advisor != nil, riskSummary.hasJudgedItems {
                    RiskSummaryBar(summary: riskSummary)
                        .padding(.top, 6)
                        .help("Sizes of the items listed below, by the risk of removing them. No group is safe to remove as a whole.")
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 14)

            Table(rows, selection: $selection, sortOrder: $sortOrder, columnCustomization: columns) {
                TableColumn("Name", value: \.name) { row in
                    NameCell(row: row)
                }
                .width(min: 150, ideal: 170)
                .customizationID("name")
                .disabledCustomizationBehavior(.visibility)
                TableColumn("Size", value: \.size) { row in
                    Text(formatted(row.size)).monospacedDigit()
                }
                .width(min: 76, ideal: 90, max: 120)
                .alignment(.numeric)
                .customizationID("size")
                .disabledCustomizationBehavior(.visibility)
                if let advisor {
                    TableColumn("Risk if Removed", value: \.riskRank) { row in
                        RiskBadge(risk: row.risk, highlighted: advisor.justAnswered.contains(row.id))
                    }
                    .width(min: 116, ideal: 124, max: 150)
                    .customizationID("risk")
                    if hasRoomForWhat {
                        TableColumn("What It Is") { row in
                            Text(row.what ?? "")
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .help(row.what ?? "")
                        }
                        .width(min: 110, ideal: 160)
                        .customizationID("what")
                    }
                }
                TableColumn("Folder", value: \.location) { row in
                    Text(row.location)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .customizationID("folder")
                .defaultVisibility(.hidden)
            }
            .alternatingRowBackgrounds(.disabled)
            .onGeometryChange(for: Bool.self, of: { $0.size.width >= Self.widthForWhat }) { hasRoomForWhat = $0 }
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
            .overlay {
                if rows.isEmpty, systemItemCount > 0 {
                    ContentUnavailableView("Only system files", systemImage: "gearshape",
                                           description: Text("The largest items of this type are in system folders, so they are hidden."))
                }
            }
            if systemItemCount > 0 {
                Divider()
                SystemItemsLine(count: systemItemCount, isShown: showsSystemItems)
            }
        }
        .navigationTitle(category.title)
    }
}

/// The item's name over its folder. Two lines give both the full width of
/// the column, so neither is cut to a few letters in a narrow window.
private struct NameCell: View {
    let row: ItemRow

    var body: some View {
        HStack(spacing: 10) {
            FileIcon(url: row.item.url, size: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(row.location)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.vertical, 3)
        .help(row.item.url.path)
        .accessibilityElement(children: .combine)
    }
}

/// The icon Finder shows for a file or folder.
struct FileIcon: View {
    let url: URL
    let size: CGFloat

    var body: some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
            .resizable()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

func formatted(_ bytes: Int64) -> String {
    bytes.formatted(.byteCount(style: .file))
}
