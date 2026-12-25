import AppKit
import SwiftUI

/// Low space notifications and opening at login.
struct GeneralSettingsView: View {
    let alerts: AlertsModel?
    let loginItem: LoginItemModel?

    var body: some View {
        Form {
            if let alerts {
                NotificationSection(alerts: alerts)
            }
            if let loginItem {
                LoginSection(loginItem: loginItem)
            }
        }
        .formStyle(.grouped)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
        .onAppear(perform: refresh)
    }

    /// Picks up changes made in System Settings while this window was open.
    private func refresh() {
        loginItem?.refresh()
        if let alerts { Task { await alerts.refreshAuthorization() } }
    }
}

private struct NotificationSection: View {
    let alerts: AlertsModel

    var body: some View {
        Section {
            Toggle("Notify me when space is low", isOn: Binding(
                get: { alerts.notifies },
                set: { isOn in Task { await alerts.setNotifies(isOn) } }))
            if alerts.authorization == .denied {
                Label("Notifications for Storage Council are turned off in System Settings > Notifications.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
            }
            if let failure = alerts.permissionFailure {
                Label("macOS could not ask for permission to notify: \(failure)", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
            }
            if let failure = alerts.postFailure {
                Label("The last notification could not be shown: \(failure)", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Notifications")
        } footer: {
            Text("While Storage Council runs, in its window or the menu bar, it reads free space every 15 minutes and when the Mac wakes. It notifies once when free space falls below 20 GB and again below 10 GB, and not again until free space is 2 GB above that limit.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct LoginSection: View {
    let loginItem: LoginItemModel

    var body: some View {
        Section {
            Toggle("Open at login", isOn: Binding(get: { loginItem.isOn }, set: { loginItem.setOn($0) }))
            switch loginItem.status {
            case .requiresApproval:
                HStack {
                    Label("Turned off in System Settings > General > Login Items.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Open Login Items") { loginItem.openLoginItemsSettings() }
                }
            case .notFound:
                Label("macOS could not find this copy of Storage Council. Move it to the Applications folder and try again.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
            case .enabled, .notRegistered:
                EmptyView()
            }
            if let failure = loginItem.failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Login")
        } footer: {
            Text("At login Storage Council starts in the menu bar only. It opens no window and does not scan.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
