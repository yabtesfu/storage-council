import SwiftUI

/// The main window's sheets. A window shows one sheet at a time, so one
/// place decides which: cleanup and send requests come before Settings,
/// which waits for them to close.
struct WindowSheets: ViewModifier {
    let model: ScanModel
    let alerts: AlertsModel?
    let loginItem: LoginItemModel?
    let settings: SettingsPresenter?

    enum Sheet: Identifiable {
        case cleanup(CleanupModel)
        case request(AdvisorModel, AdviceRequestPreview)
        case settings(SettingsPresenter)

        var id: String {
            switch self {
            case .cleanup: "cleanup"
            case .request(_, let request): "request \(request.id)"
            case .settings: "settings"
            }
        }
    }

    static func current(model: ScanModel, settings: SettingsPresenter?) -> Sheet? {
        if let cleanup = model.cleanup, cleanup.stage != nil { return .cleanup(cleanup) }
        if let advisor = model.advisor, let request = advisor.pendingRequest { return .request(advisor, request) }
        if let settings, settings.isRequested { return .settings(settings) }
        return nil
    }

    private func dismissCurrent() {
        switch Self.current(model: model, settings: settings) {
        case .cleanup(let cleanup): cleanup.dismiss()
        case .request(let advisor, _): advisor.cancelRequest()
        case .settings(let settings): settings.close()
        case nil: break
        }
    }

    func body(content: Content) -> some View {
        content
            .sheet(item: Binding(get: { Self.current(model: model, settings: settings) }, set: { if $0 == nil { dismissCurrent() } })) { sheet in
                Group {
                    switch sheet {
                    case .cleanup(let cleanup):
                        CleanupSheet(cleanup: cleanup) { model.advisor?.advice[$0]?.shown?.risk }
                    case .request(let advisor, let request):
                        SendConfirmationSheet(advisor: advisor, request: request)
                    case .settings(let settings):
                        SettingsView(model: model, alerts: alerts, loginItem: loginItem, settings: settings)
                    }
                }
                .environment(settings)
            }
            .alert(
                "The request was not prepared",
                isPresented: Binding(get: { model.advisor?.prepareFailure != nil }, set: { if !$0 { model.advisor?.prepareFailure = nil } })
            ) {
                Button("OK") {}
            } message: {
                Text(model.advisor?.prepareFailure ?? "")
            }
    }
}
