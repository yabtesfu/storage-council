import AppKit
import SwiftUI

/// The menu bar icon. It exists for the app's whole life, so it gives the
/// window opener its action, which needs SwiftUI's `openWindow`.
public struct MenuBarLabel: View {
    let opener: MainWindowOpener
    @Environment(\.openWindow) private var openWindow

    public init(opener: MainWindowOpener) {
        self.opener = opener
    }

    public var body: some View {
        Image(nsImage: MenuBarGlyph.image)
            .accessibilityLabel("Storage Council")
            .task {
                opener.register {
                    NSApp.activate()
                    openWindow(id: MainWindow.id)
                }
            }
    }
}

/// The menu bar menu: free space, the last scan and ways into the app.
public struct MenuBarMenu: View {
    let alerts: AlertsModel
    let history: HistoryModel
    let opener: MainWindowOpener
    let settings: SettingsPresenter
    let model: ScanModel
    @Environment(\.openWindow) private var openWindow

    public init(alerts: AlertsModel, history: HistoryModel, opener: MainWindowOpener, settings: SettingsPresenter, model: ScanModel) {
        self.alerts = alerts
        self.history = history
        self.opener = opener
        self.settings = settings
        self.model = model
    }

    public var body: some View {
        Text(Self.spaceLine(alerts.latest, failure: alerts.readFailure))
        Text(Self.lastScanLine(history.lastRecord?.date, size: history.lastRecord?.totals.allocatedSize))
        Divider()
        Button("Open Storage Council") { opener.open() }
        // Activated first: an app without a Dock icon can otherwise open
        // the window behind other apps' windows.
        Button("Scan History") {
            NSApp.activate()
            openWindow(id: HistoryWindow.id)
        }
        Button("Settings…") { settings.show(in: opener, of: model) }
        .keyboardShortcut(",")
        Divider()
        Button("Quit Storage Council") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    /// A failed read keeps the last figure, with its time, so it is not
    /// mistaken for a current one.
    static func spaceLine(_ sample: CapacitySample?, failure: String? = nil) -> String {
        guard let sample else { return failure == nil ? "Reading disk space…" : "Free space could not be read" }
        guard let available = sample.availableBytes else { return "Free space not reported for \(sample.volumeName)" }
        let line = "\(formatted(available)) available of \(formatted(sample.totalBytes))"
        return failure == nil ? line : "\(line) at \(sample.date.formatted(date: .omitted, time: .shortened))"
    }

    static func lastScanLine(_ date: Date?, size: Int64?) -> String {
        guard let date, let size else { return "Not scanned yet" }
        return "Last scan: \(date.formatted(date: .abbreviated, time: .shortened)), \(formatted(size)) on disk"
    }
}

public enum MainWindow {
    public static let id = "main"
}

public enum HistoryWindow {
    public static let id = "history"
}

/// The Dock icon shows while any of the app's windows is open or minimized,
/// so History keeps its app menu and a way back. With every
/// window closed the app goes on in the menu bar.
@MainActor
public enum DockIcon {
    /// Hides the Dock icon after the last window closes. Call once at launch.
    public static func hideWhenWindowsClose() {
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { _ in
            // The closing window still counts as visible during the notification.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if !hasOpenWindow { NSApp.setActivationPolicy(.accessory) }
                }
            }
        }
    }

    /// Windows that can become main: the menu bar icon's own windows cannot.
    static var hasOpenWindow: Bool {
        NSApp.windows.contains { $0.canBecomeMain && ($0.isVisible || $0.isMiniaturized) }
    }
}

extension View {
    /// Shows the Dock icon while this window is open. Minimizing keeps it,
    /// because only closing a window hides the icon.
    public func showsDockIcon() -> some View {
        onAppear { NSApp.setActivationPolicy(.regular) }
    }
}

/// The app icon's stack of drives, with one lifted out, as a one-color
/// glyph that macOS tints to match the menu bar.
@MainActor
enum MenuBarGlyph {
    static let image: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 16), flipped: false) { _ in
            NSColor.black.setFill()
            for y in [0.5, 5.25] { drive(NSRect(x: 1.5, y: y, width: 15, height: 3.75)).fill() }
            let lift = NSAffineTransform()
            lift.translateX(by: 9, yBy: 12)
            lift.rotate(byDegrees: 9)
            lift.concat()
            drive(NSRect(x: -7.5, y: -1.875, width: 15, height: 3.75)).fill()
            return true
        }
        image.isTemplate = true
        return image
    }()

    /// A drive with its light cut out, by the even-odd rule.
    private static func drive(_ rect: NSRect) -> NSBezierPath {
        let path = NSBezierPath(roundedRect: rect, xRadius: 1.25, yRadius: 1.25)
        path.appendOval(in: NSRect(x: rect.maxX - 3.4, y: rect.midY - 0.75, width: 1.5, height: 1.5))
        path.windingRule = .evenOdd
        return path
    }
}
