import PlinthModel

/// The command bar's "Switch to tab" for a page on another window's bar.
extension BrowserWindowController {
    /// Brings the window forward (back from the Dock, or reopened if it was closed) and gives its page the keys.
    func bringForward(_ id: WindowID) {
        app.showController(for: id)
        guard let other = app.controller(for: id) else { return }
        other.refreshContent()
        other.focusPage()
    }
}
