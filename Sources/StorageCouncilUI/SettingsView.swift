import AppKit
import SwiftUI

/// The app's Settings, shown as a sheet over the main window. A pane appears
/// for each part the app offers.
struct SettingsView: View {
    let model: ScanModel
    let alerts: AlertsModel?
    let loginItem: LoginItemModel?
    @Bindable var settings: SettingsPresenter

    private var panes: [SettingsPresenter.Pane] {
        var panes: [SettingsPresenter.Pane] = []
        if alerts != nil || loginItem != nil { panes.append(.general) }
        if model.cleanup != nil { panes.append(.cleanup) }
        if model.advisor != nil { panes.append(.advisor) }
        return panes
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 12) {
                Text("Settings")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Picker("Section", selection: $settings.pane) {
                    ForEach(panes, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            .padding(.top, 18)
            .padding(.bottom, 4)

            Group {
                switch panes.contains(settings.pane) ? settings.pane : panes.first {
                case .general: GeneralSettingsView(alerts: alerts, loginItem: loginItem)
                case .cleanup: if let cleanup = model.cleanup { CleanupSettingsView(cleanup: cleanup) }
                case .advisor: if let advisor = model.advisor { AdvisorSettingsView(advisor: advisor) }
                case nil: EmptyView()
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)

            Divider()
            HStack {
                Spacer()
                // Escape, not Return: Return in the key field saves the key.
                Button("Done") { settings.close() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        // One size for every pane, so switching never resizes the sheet. Tall
        // enough for the advisor with its key box and model field both open.
        .frame(width: 540, height: 540)
        .background(AllowsQuitting())
    }
}

/// Lets the app quit while Settings is open. AppKit otherwise ignores Quit
/// while a sheet is up, which is right for the cleanup sheet but not here.
private struct AllowsQuitting: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { SheetView() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class SheetView: NSView {
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            // SwiftUI can reuse the sheet's window for the next sheet.
            if newWindow !== window { window?.preventsApplicationTerminationWhenModal = true }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.preventsApplicationTerminationWhenModal = false
        }
    }
}

private extension SettingsPresenter.Pane {
    var title: String {
        switch self {
        case .general: "General"
        case .cleanup: "Cleanup"
        case .advisor: "Advisor"
        }
    }
}
