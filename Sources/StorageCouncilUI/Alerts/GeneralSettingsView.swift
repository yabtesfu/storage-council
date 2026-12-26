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

    /// Picks up changes made in System Settings while this pane was open.
    private func refresh() {
        loginItem?.refresh()
        if let alerts { Task { await alerts.refreshAuthorization() } }
    }
}

private struct NotificationSection: View {
    let alerts: AlertsModel
    @Environment(\.openURL) private var openURL

    /// Opens the Notifications pane and changes nothing. The identifier is
    /// the bundle identifier of NotificationsSettings.appex, which allows
    /// this URL scheme (checked on macOS 27.3).
    private static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!

    var body: some View {
        Section {
            Toggle("Notify me when space is low", isOn: Binding(
                get: { alerts.notifies },
                set: { isOn in Task { await alerts.setNotifies(isOn) } }))
            if alerts.authorization == .denied {
                HStack {
                    Label("Turned off in System Settings > Notifications.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Open Notifications") { openURL(Self.settingsURL) }
                }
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
            Text("You are told once when free space falls below 20 GB, and once more below 10 GB. A limit counts again after free space rises 2 GB above it. Storage Council checks every 15 minutes while it runs, and when the Mac wakes.")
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
            Text("Starts in the menu bar only, with no window and no scan.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
