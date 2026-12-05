import AppKit
import PlinthCEF
import PlinthModel

/// Links a page makes for another app on the Mac: Meet's "Open System Settings" (x-apple.systempreferences:),
/// mailto:, a meeting app's own link. Chromium leaves them as a blank page, so Lintel asks the person and then
/// lets macOS open them. Asking first stops a page from starting apps by itself, as in Safari and Chrome.
@MainActor
final class OtherApps {
    unowned let app: ChromiumApp
    /// Scripted checks answer for the person (`otherapp open|cancel`); nil asks.
    var debugAnswer: Bool?
    /// One question at a time, so a page can't pile them up.
    private var asking = false

    init(app: ChromiumApp) { self.app = app }

    /// A link from a page: the question shows on the window showing it.
    func request(_ url: URL, from page: PageID) {
        let window = app.windowShowing(page).flatMap { app.controller(for: $0)?.window }
        request(url, site: app.store.page(page)?.url.host, in: window)
    }

    /// `site` names who asks; `window` is where the question shows (none: it isn't asked).
    func request(_ url: URL, site: String?, in window: NSWindow?) {
        guard !asking else { return }
        // Only the scheme is logged: these links can carry a meeting's passcode or an address.
        let scheme = url.scheme ?? "-"
        guard let appURL = NSWorkspace.shared.urlForApplication(toOpen: url) else {
            PCEFRuntime.log("other app: nothing on this Mac opens \(scheme): links")
            return
        }
        let name = Self.name(of: appURL)
        let site = site ?? "This page"
        if let answer = debugAnswer {
            DebugSteps.log("other app: \(site) asks to open \(scheme): in \(name) -> \(answer ? "open" : "cancel")")
            if answer { NSWorkspace.shared.open(url) }
            return
        }
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "Open “\(name)”?"
        alert.informativeText = "\(site) wants to open \(name)."
        alert.addButton(withTitle: "Open")
        alert.addButton(withTitle: "Cancel")
        asking = true
        window.makeKeyAndOrderFront(nil)
        alert.beginSheetModal(for: window) { [weak self] response in
            self?.asking = false
            if response == .alertFirstButtonReturn { NSWorkspace.shared.open(url) }
        }
    }

    /// The app's name as Finder shows it, without ".app".
    static func name(of appURL: URL) -> String {
        let name = FileManager.default.displayName(atPath: appURL.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }
}
