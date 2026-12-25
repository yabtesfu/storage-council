import SwiftUI

/// The app's Settings window. A tab appears for each part the app offers.
public struct SettingsView: View {
    let model: ScanModel
    let alerts: AlertsModel?
    let loginItem: LoginItemModel?

    public init(model: ScanModel, alerts: AlertsModel? = nil, loginItem: LoginItemModel? = nil) {
        self.model = model
        self.alerts = alerts
        self.loginItem = loginItem
    }

    public var body: some View {
        TabView {
            if alerts != nil || loginItem != nil {
                Tab("General", systemImage: "gearshape") {
                    GeneralSettingsView(alerts: alerts, loginItem: loginItem)
                }
            }
            if let cleanup = model.cleanup {
                Tab("Cleanup", systemImage: "trash") {
                    CleanupSettingsView(cleanup: cleanup)
                }
            }
            if let advisor = model.advisor {
                Tab("Advisor", systemImage: "sparkles") {
                    AdvisorSettingsView(advisor: advisor)
                }
            }
        }
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
    }
}
