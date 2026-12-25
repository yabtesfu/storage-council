import AppKit
import StorageCouncilUI
import SwiftUI
import UserNotifications

@main
struct StorageCouncilApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        // Suppressed so that a launch at login stays in the menu bar; the
        // delegate opens it for every other launch.
        Window("Storage Council", id: MainWindow.id) {
            ContentView(model: delegate.model)
                .frame(minWidth: 760, minHeight: 480)
                .showsDockIcon()
        }
        .defaultLaunchBehavior(.suppressed)
        // A window restored from the last session would appear at login.
        .restorationBehavior(.disabled)

        Window("Scan History", id: HistoryWindow.id) {
            HistoryView(history: delegate.history)
                .frame(minWidth: 720, minHeight: 360)
                .showsDockIcon()
        }
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)

        MenuBarExtra {
            MenuBarMenu(alerts: delegate.alerts, history: delegate.history, opener: delegate.opener)
        } label: {
            MenuBarLabel(opener: delegate.opener)
        }

        Settings {
            SettingsView(model: delegate.model, alerts: delegate.alerts, loginItem: delegate.loginItem)
                .showsDockIcon()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let history = HistoryModel.production()
    lazy var model = ScanModel(advisor: .production(), cleanup: .production(), history: history)
    let alerts = AlertsModel.production()
    let loginItem = LoginItemModel.production()
    let opener = MainWindowOpener()
    // The notification center holds its delegate weakly.
    private var clickHandler: NotificationClickHandler?

    /// The notification delegate is set before launch finishes, so a click
    /// on a notification that launched the app is delivered to it.
    func applicationWillFinishLaunching(_ notification: Notification) {
        let handler = NotificationClickHandler { [opener] in opener.open() }
        clickHandler = handler
        UNUserNotificationCenter.current().delegate = handler
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        DockIcon.hideWhenWindowsClose()
        alerts.start()
        Task { await history.load() }
        if LaunchContext.isLoginLaunch {
            NSApp.setActivationPolicy(.accessory)
        } else {
            opener.open()
        }
    }

    /// Opening the app again, from Finder, Spotlight or the Dock, shows the
    /// main window, even when History or Settings is the only one open.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        opener.open()
        // Handled here, so AppKit does not reopen a window of its own choice.
        return false
    }

    /// Closing the window leaves the app in the menu bar, so checks go on.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
