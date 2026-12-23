import StorageCouncilUI
import SwiftUI

@main
struct StorageCouncilApp: App {
    @State private var model = ScanModel(cleanup: .production())

    var body: some Scene {
        Window("Storage Council", id: "main") {
            ContentView(model: model)
                .frame(minWidth: 760, minHeight: 480)
        }
        Settings {
            SettingsView(model: model)
        }
    }
}
