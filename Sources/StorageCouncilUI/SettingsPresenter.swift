import Observation

/// Opens Settings on top of the main window. Settings is a sheet, not a
/// window of its own, so it stays with the app in full screen too.
@MainActor
@Observable
public final class SettingsPresenter {
    public enum Pane: Hashable, Sendable {
        case general, cleanup, advisor
    }

    /// Set from a sheet, it stays set until that sheet closes; Settings then
    /// follows it.
    public private(set) var isRequested = false
    var pane: Pane = .general

    public init() {}

    /// `nil` keeps the pane that was open last.
    public func show(_ pane: Pane? = nil) {
        if let pane { self.pane = pane }
        isRequested = true
    }

    /// Opens the main window first when it is closed or behind other apps.
    /// While another sheet or alert is up, the window comes forward with it
    /// and Settings does not wait to open by itself later.
    public func show(in opener: MainWindowOpener, of model: ScanModel) {
        opener.open()
        let isBusy = WindowSheets.current(model: model, settings: nil) != nil || model.advisor?.prepareFailure != nil
        if !isBusy { show() }
    }

    public func close() { isRequested = false }
}
