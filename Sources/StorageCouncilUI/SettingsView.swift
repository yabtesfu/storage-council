import SwiftUI

/// The app's Settings window. A tab appears for each part the app offers.
public struct SettingsView: View {
    let model: ScanModel

    public init(model: ScanModel) {
        self.model = model
    }

    public var body: some View {
        TabView {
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
