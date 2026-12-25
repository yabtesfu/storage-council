import AppKit
import Foundation
import Observation
import ServiceManagement

public enum LoginItemStatus: Sendable, Equatable {
    case enabled
    /// Registered, but turned off in System Settings > General > Login Items.
    case requiresApproval
    case notRegistered
    /// The system cannot find the app to register, for example a copy run
    /// from a disk image.
    case notFound
}

/// Registers the app to open at login. Tests use a fake, so no test changes
/// the user's login items.
public protocol LoginItemService: Sendable {
    var status: LoginItemStatus { get }
    func register() throws
    func unregister() throws
}

public struct MainAppLoginItem: LoginItemService {
    public init() {}

    public var status: LoginItemStatus {
        switch SMAppService.mainApp.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notFound: .notFound
        default: .notRegistered
        }
    }

    public func register() throws { try SMAppService.mainApp.register() }
    public func unregister() throws { try SMAppService.mainApp.unregister() }
}

/// The Open at Login switch. The system's record is the only state: it is
/// read again whenever Settings appears or the app becomes active, so a
/// change made in System Settings shows here.
@MainActor
@Observable
public final class LoginItemModel {
    public private(set) var status: LoginItemStatus
    private(set) var failure: String?
    private let service: any LoginItemService

    public init(service: any LoginItemService) {
        self.service = service
        status = service.status
    }

    public static func production() -> LoginItemModel {
        LoginItemModel(service: MainAppLoginItem())
    }

    /// On when registered, including when System Settings holds it for approval.
    var isOn: Bool { status == .enabled || status == .requiresApproval }

    func refresh() {
        status = service.status
    }

    func setOn(_ isOn: Bool) {
        do {
            if isOn { try service.register() } else { try service.unregister() }
            failure = nil
        } catch {
            failure = error.localizedDescription
        }
        refresh()
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

/// Opens the main window from places that have no SwiftUI environment, such
/// as the app delegate and the notification handler. A request made before
/// the menu bar label registers the action waits for it.
@MainActor
public final class MainWindowOpener {
    private var pending = false
    private var action: (() -> Void)?

    public init() {}

    public func register(_ action: @escaping () -> Void) {
        self.action = action
        if pending {
            pending = false
            action()
        }
    }

    public func open() {
        if let action { action() } else { pending = true }
    }
}

public enum LaunchContext {
    /// Whether macOS opened the app as a login item. Valid only while the
    /// launch event is being handled, so read it in
    /// `applicationDidFinishLaunching`.
    @MainActor
    public static var isLoginLaunch: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventID == kAEOpenApplication
        else { return false }
        return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }
}
