import StorageCouncilCore
import SwiftUI

struct Sidebar: View {
    @Bindable var model: ScanModel
    let settings: SettingsPresenter?

    var body: some View {
        List(selection: $model.selectedCategory) {
            Section {
                CapacitySummary(capacity: model.capacity, error: model.capacityError)
                    .selectionDisabled()
            }
            if !model.categoryRows.isEmpty {
                Section("By type") {
                    ForEach(model.categoryRows) { row in
                        CategoryRowView(row: row)
                            .tag(row.category)
                    }
                }
            }
        }
        // Gray icons: color is kept for the selection and for warnings.
        .listItemTint(.monochrome)
        .safeAreaBar(edge: .bottom, spacing: 0) {
            SidebarFooter(unmeasured: model.unmeasured, settings: settings)
        }
    }
}

/// One line pinned to the bottom of the sidebar: what the scan could not
/// measure, and Settings.
struct SidebarFooter: View {
    let unmeasured: UnmeasuredCounts
    let settings: SettingsPresenter?
    @State private var showsDetails = false

    var body: some View {
        HStack(spacing: 8) {
            if !unmeasured.isEmpty {
                Button { showsDetails.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "info.circle")
                        // Short, to fit the narrowest sidebar.
                        Text("\(unmeasured.total) not measured")
                            .lineLimit(1)
                            .accessibilityLabel("^[\(unmeasured.total) item](inflect: true) not measured")
                    }
                    .contentShape(.rect)
                }
                .help("See which items are missing from the totals and why.")
                .popover(isPresented: $showsDetails, arrowEdge: .trailing) {
                    UnmeasuredDetails(unmeasured: unmeasured) { showsDetails = false }
                }
            }
            Spacer(minLength: 0)
            if let settings {
                Button("Settings", systemImage: "gearshape") { settings.show() }
                    .labelStyle(.iconOnly)
                    .font(.title3)
                    .help("Settings")
            }
        }
        .buttonStyle(.borderless)
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

/// Why items are missing from the totals. Full Disk Access is explained only
/// after a scan in which macOS refused to read items, because the app cannot
/// tell whether it has Full Disk Access without reading a protected file.
struct UnmeasuredDetails: View {
    let unmeasured: UnmeasuredCounts
    let close: () -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Not measured")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text("The sizes of these items are missing from the totals.")
                    .foregroundStyle(.secondary)
            }
            if unmeasured.protectedByMacOS > 0 {
                VStack(alignment: .leading, spacing: 8) {
                    Reason(systemImage: "lock", title: "^[\(unmeasured.protectedByMacOS) item](inflect: true) protected by macOS",
                           text: "Full Disk Access lets Storage Council read items kept private by macOS privacy settings. Items protected by System Integrity Protection stay unreadable either way.\n\nTo allow it, turn on Storage Council under Full Disk Access, or add it with the + button. If macOS asks, quit and reopen the app. Then scan again. Storage Council never changes this setting itself.")
                    Button("Open Privacy & Security") {
                        openURL(FullDiskAccess.settingsURL)
                        close()
                    }
                    .padding(.leading, 26)
                }
            }
            if unmeasured.unreadable > 0 {
                Reason(systemImage: "exclamationmark.triangle", title: "^[\(unmeasured.unreadable) item](inflect: true) could not be read",
                       text: "File permissions did not allow it, the items disappeared during the scan, or reading them failed.")
            }
            if unmeasured.cloudOnly > 0 {
                Reason(systemImage: "icloud", title: "^[\(unmeasured.cloudOnly) folder](inflect: true) only in iCloud",
                       text: "Listing a folder that is not on this Mac would download it, so the scan skips it.")
            }
        }
        .font(.callout)
        .padding(18)
        .frame(width: 360, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private struct Reason: View {
        let systemImage: String
        let title: LocalizedStringKey
        let text: String

        var body: some View {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: systemImage)
                    .frame(width: 18)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).fontWeight(.medium)
                    Text(text).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
}

struct CapacitySummary: View {
    let capacity: VolumeCapacity?
    let error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let capacity {
                let available = capacity.availableForImportantUsage ?? capacity.available
                let used = max(capacity.total - available, 0)
                let fraction = min(Double(used) / Double(max(capacity.total, 1)), 1)
                Text(capacity.volumeName)
                    .font(.headline)
                    .lineLimit(1)
                Capsule()
                    .fill(.quaternary)
                    .overlay(alignment: .leading) {
                        GeometryReader { proxy in
                            Capsule()
                                // Red only when less than a tenth is left.
                                .fill(fraction > 0.9 ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                                .frame(width: max(proxy.size.width * fraction, 6))
                        }
                    }
                    .frame(height: 6)
                    .accessibilityElement()
                    .accessibilityLabel("Disk space used")
                    .accessibilityValue("\(formatted(used)) of \(formatted(capacity.total))")
                Text("\(formatted(available)) free of \(formatted(capacity.total))")
                    .font(.callout)
                    .monospacedDigit()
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
        .padding(.vertical, 6)
    }
}

private struct CategoryRowView: View {
    let row: CategoryRow

    var body: some View {
        HStack {
            Label(row.category.sidebarTitle, systemImage: row.category.symbolName)
                .lineLimit(1)
            Spacer()
            Text(formatted(row.size.allocatedSize))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .layoutPriority(1)
        }
        .help(row.category.title)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.category.title), \(formatted(row.size.allocatedSize))")
    }
}

extension FileCategory {
    /// The title, shortened where the full one does not fit the sidebar. The
    /// detail column always shows the full title.
    var sidebarTitle: String {
        self == .caches ? "Caches" : title
    }

    /// An SF Symbol for the sidebar.
    var symbolName: String {
        switch self {
        case .apps: "square.grid.2x2"
        case .videos: "film"
        case .images: "photo"
        case .audio: "music.note"
        case .documents: "doc.text"
        case .archives: "archivebox"
        case .diskImages: "externaldrive"
        case .developerFiles: "hammer"
        case .aiModels: "cpu"
        case .logs: "list.bullet.rectangle"
        case .caches: "clock"
        case .appData: "folder.badge.gearshape"
        case .systemFiles: "gearshape"
        case .other: "questionmark.folder"
        }
    }
}
