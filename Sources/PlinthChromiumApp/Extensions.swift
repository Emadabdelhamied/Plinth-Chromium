import AppKit
import Observation
import PlinthCEF
import PlinthExtensions
import PlinthModel

/// One Chromium profile's extensions: what is installed, what is pinned and what each button shows.
@MainActor
@Observable
final class ExtensionProfile {
    @ObservationIgnored let directory: URL
    @ObservationIgnored let profile: PCEFProfile
    private(set) var items: [InstalledExtension]
    private(set) var pins: ExtensionPins
    /// Each extension's button by tab id (`ActionState.noTab` where there is no page).
    fileprivate(set) var states: [String: [Int: ActionState]] = [:]

    @ObservationIgnored fileprivate var disk: [InstalledExtension]
    @ObservationIgnored fileprivate var hasLiveList = false
    @ObservationIgnored fileprivate var probes: [String: ExtensionAgent] = [:]
    @ObservationIgnored fileprivate var manager: ExtensionAgent?
    @ObservationIgnored fileprivate var managerIdle: Task<Void, Never>?
    @ObservationIgnored fileprivate var refreshing: Task<Void, Never>?
    @ObservationIgnored fileprivate var refreshStarted = Date.distantPast
    @ObservationIgnored fileprivate var diskStamp = ""
    @ObservationIgnored fileprivate var folders: [String]

    init(directory: URL, profile: PCEFProfile) {
        self.directory = directory
        self.profile = profile
        let found = InstalledExtensions.scan(profile: directory)
        disk = found
        items = found
        pins = ExtensionPins.load(from: directory)
        diskStamp = Self.stamp(directory)
        folders = Self.folders(directory)
    }

    /// Where Chromium unpacks store installs: one folder each, there before its preferences are written.
    fileprivate static func folders(_ directory: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("Extensions").path)) ?? []).sorted()
    }

    /// The pinned extensions, in toolbar order.
    var toolbar: [InstalledExtension] { pins.toolbar(items) }

    func item(_ id: String) -> InstalledExtension? { items.first { $0.id == id } }

    fileprivate func setPinned(_ id: String, _ on: Bool) {
        pins.set(id, pinned: on)
        pins.save(to: directory)
    }

    /// Forgets a removed extension, so installing it again counts as new.
    fileprivate func forget(_ id: String) {
        pins.set(id, pinned: false)
        pins.known?.removeAll { $0 == id }
        pins.save(to: directory)
    }

    fileprivate func apply(_ found: [InstalledExtension]) {
        hasLiveList = true
        var updated = pins
        // Both lists: Chromium may still be loading some at launch, and they must keep their pins.
        updated.sync(installed: found.map(\.id) + disk.map(\.id).filter { id in !found.contains { $0.id == id } })
        if updated != pins {
            pins = updated
            pins.save(to: directory)
        }
        if items != found { items = found }
        let running = Set(found.filter(\.isEnabled).map(\.id))
        for (id, probe) in probes where !running.contains(id) {
            probe.close()
            probes[id] = nil
        }
        for id in states.keys where !running.contains(id) { states[id] = nil }
    }

    /// Changes when something was installed, updated or removed: the unpacked folders, and when Chromium
    /// last wrote its preferences.
    fileprivate static func stamp(_ directory: URL) -> String {
        let files = FileManager.default
        let written = ["Secure Preferences", "Preferences"].map { name in
            let path = directory.appendingPathComponent(name).path
            let date = (try? files.attributesOfItem(atPath: path))?[.modificationDate] as? Date
            return String(date?.timeIntervalSince1970 ?? 0)
        }
        return (folders(directory) + written).joined(separator: "|")
    }

    fileprivate func closeAgents() {
        probes.values.forEach { $0.close() }
        probes = [:]
        manager?.close()
        manager = nil
        managerIdle?.cancel()
    }
}

/// Chrome extensions in Plinth's own UI. Chromium's toolbar is hidden, so Plinth draws the pinned
/// buttons and the extensions menu itself and runs what a click would:
///
/// - A popup opens under its button in a small window of its own. It is an extension browser (see
///   `PCEFBrowserKind`), not a tab, and the page in front is made Chromium's active window, so
///   `chrome.tabs.query({active: true, currentWindow: true})` finds that page.
/// - A button without a popup fires `action.onClicked` in the extension's service worker.
/// - Badges, titles and greyed buttons are read from a hidden page of each pinned extension.
///
/// What Chrome would do and this can't: a click doesn't grant `activeTab`, and icons changed at run time
/// aren't readable, so buttons show the manifest's icon.
@MainActor
@Observable
final class ExtensionsController: NSObject, PCEFBrowserDelegate {
    @ObservationIgnored unowned let app: ChromiumApp
    @ObservationIgnored private var profiles: [String: ExtensionProfile] = [:]
    /// The extension whose popup is open.
    private(set) var openPopupID: String?
    /// Opens or closes a window's extensions menu from outside its button (scripted checks).
    var menuRequest: MenuRequest?

    struct MenuRequest: Equatable {
        var window: WindowID
        var show: Bool
    }
    /// Each page's tab id, as extensions number them.
    private var tabs: [PageID: Tab] = [:]

    @ObservationIgnored private var popup: Popup?
    @ObservationIgnored private var monitors: [Any] = []
    /// A popup a click just closed: the same click on its button must not open it again.
    @ObservationIgnored private var dismissed: (id: String, at: Date)?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var ticks = 0
    @ObservationIgnored private var polling = false
    @ObservationIgnored private var identifying = false
    @ObservationIgnored private var inactiveSince: Date?
    @ObservationIgnored private var stopped = false

    private struct Tab {
        var browser: ObjectIdentifier
        var id: Int
    }

    private struct Popup {
        var id: String
        var browser: PCEFBrowser
        weak var parent: NSWindow?
        /// The button, relative to the parent window's origin, so the popup follows the window.
        var anchor: NSRect
        /// The page it is about, which Chromium counts as active while it is open.
        var page: PCEFBrowser?
        var content = CGSize(width: 360, height: 480)
        var isShown = false
    }

    init(app: ChromiumApp) {
        self.app = app
        super.init()
    }

    /// Starts reading Chromium's own list and watching for changes.
    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // Chromium loads the profile's extensions during its first moments.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard let self, !self.stopped else { return }
            await self.refresh(self.profile(directory: self.app.chromiumProfileDirectory, profile: .shared))
            self.markFrontPage()
        }
    }

    func terminate() {
        stopped = true
        timer?.invalidate()
        closePopup()
        profiles.values.forEach { $0.closeAgents() }
    }

    // MARK: Profiles

    /// A profile is being deleted: its hidden pages go with it.
    func forgetProfile(at directory: URL) {
        profiles.removeValue(forKey: directory.path)?.closeAgents()
    }

    /// The extensions of the profile a window's pages use. Private windows have none.
    func profile(for window: WindowID) -> ExtensionProfile? {
        guard !app.store.isPrivate(window: window) else { return nil }
        return profile(directory: app.chromiumProfileDirectory(for: window), profile: app.chromiumProfile(for: window))
    }

    private func profile(directory: URL, profile: PCEFProfile) -> ExtensionProfile {
        if let existing = profiles[directory.path] { return existing }
        let state = ExtensionProfile(directory: directory, profile: profile)
        profiles[directory.path] = state
        // Views ask while they draw; ask Chromium afterwards.
        if timer != nil {
            Task { @MainActor [weak self] in await self?.refresh(state) }
        }
        return state
    }

    /// Asks Chromium for the profile's list (opening chrome://extensions out of sight for a moment).
    func refresh(_ state: ExtensionProfile) async {
        let asked = Date()
        while let running = state.refreshing {
            await running.value
            // One that began after this was asked for has the answer; an earlier one may not.
            if state.refreshStarted > asked { return }
        }
        state.refreshStarted = Date()
        let task = Task { @MainActor [weak self] in
            // Cleared by the task itself, so whoever waited for it never finds it still here.
            defer { state.refreshing = nil }
            guard let self, !self.stopped else { return }
            let manager = self.manager(of: state)
            let live = await manager.evaluate(ExtensionScripts.list, timeout: 10)
            guard !self.stopped else { return }
            state.disk = InstalledExtensions.scan(profile: state.directory)
            state.folders = ExtensionProfile.folders(state.directory)
            if let found = ExtensionCatalog.items(live: live, disk: state.disk, profile: state.directory) {
                state.apply(found)
            } else if !state.hasLiveList {
                PCEFRuntime.log("extensions: Chromium's list didn't come; showing the profile's")
            }
        }
        state.refreshing = task
        await task.value
        closeManagerSoon(state)
    }

    func refresh(window: WindowID?) {
        guard let id = window ?? app.keyWindowID, let state = profile(for: id) else { return }
        Task { @MainActor in await refresh(state) }
    }

    private func manager(of state: ExtensionProfile) -> ExtensionAgent {
        state.managerIdle?.cancel()
        if let manager = state.manager, !manager.isClosed { return manager }
        let manager = ExtensionAgent.manager(profile: state.profile)
        // A page it opens belongs on its own profile.
        manager.open = { [weak self, path = state.directory.path] url in self?.app.openStray(url, profilePath: path) }
        state.manager = manager
        return manager
    }

    private func closeManagerSoon(_ state: ExtensionProfile) {
        state.managerIdle?.cancel()
        state.managerIdle = Task { @MainActor in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, state.refreshing == nil else { return }
            state.manager?.close()
            state.manager = nil
        }
    }

    private func probe(_ id: String, in state: ExtensionProfile) -> ExtensionAgent? {
        guard !stopped, state.item(id)?.isEnabled == true else { return nil }
        if let probe = state.probes[id], !probe.isClosed { return probe }
        let probe = ExtensionAgent.probe(id, profile: state.profile)
        probe.open = { [weak self, path = state.directory.path] url in self?.app.openStray(url, profilePath: path) }
        state.probes[id] = probe
        return probe
    }

    // MARK: The page in front

    /// The page extensions should count as active: the one with the keyboard, else the selected one.
    private func frontPage() -> (window: WindowID, page: PageID, browser: PCEFBrowser)? {
        guard let window = app.keyWindowID, !app.store.isPrivate(window: window) else { return nil }
        let shown = app.controller(for: window)?.shown ?? []
        let typing = shown.first { app.pool.existing($0)?.hostWindow?.isKeyWindow == true }
        guard let page = typing ?? app.store.window(window)?.selectedPageID, let browser = app.pool.existing(page) else { return nil }
        return (window, page, browser)
    }

    /// Tells Chromium which page is in front. Clicking in Plinth's own bar changes the page without any
    /// page window getting the keyboard, and extensions' keyboard commands and background scripts ask.
    func markFrontPage() {
        guard !stopped, popup == nil, !identifying, let front = frontPage(),
              profile(for: front.window)?.items.contains(where: \.isEnabled) == true else { return }
        front.browser.setActsAsActiveWindow(true)
        front.browser.setActsAsActiveWindow(false)
    }

    /// A window's selection moved: its popup was about the page before.
    func pageSelectionChanged(_ window: WindowID) {
        if let parent = popup?.parent, parent === app.controller(for: window)?.window { closePopup() }
        pageAppeared()
    }

    /// A page has its own window now, or the selection moved.
    func pageAppeared() {
        // Once the pages are laid out.
        DispatchQueue.main.async { [weak self] in
            self?.markFrontPage()
            self?.poll()
        }
    }

    /// The page's tab id, learnt by making its window the active one and asking an extension which tab
    /// that is. One at a time, so the answer can't be about another page.
    private func tabID(of page: PageID, in state: ExtensionProfile) async -> Int? {
        guard let browser = app.pool.existing(page), browser.isCreated, browser.hostWindow != nil else { return nil }
        if let known = tabs[page], known.browser == ObjectIdentifier(browser) { return known.id }
        guard let asker = state.items.first(where: \.isEnabled).flatMap({ probe($0.id, in: state) }),
              await asker.evaluate("true") != nil else { return nil }
        for _ in 0..<60 where identifying { try? await Task.sleep(for: .milliseconds(50)) }
        guard !identifying else { return nil }
        identifying = true
        browser.setActsAsActiveWindow(true)
        let answer = await asker.evaluate(ExtensionScripts.activeTab, timeout: 3) as? [AnyHashable: Any]
        if popup?.page !== browser { browser.setActsAsActiveWindow(false) }
        identifying = false
        if let held = popup?.page { held.setActsAsActiveWindow(true) } else { markFrontPage() }
        guard let id = (answer?["id"] as? NSNumber)?.intValue else { return nil }
        // An address (shared with extensions that may see it) that isn't this page's means another answered.
        if let url = answer?["url"] as? String, !url.isEmpty, !browser.address.isEmpty, url != browser.address { return nil }
        tabs[page] = Tab(browser: ObjectIdentifier(browser), id: id)
        return id
    }

    // MARK: Buttons

    /// What an extension's button shows in a window, as last read.
    func state(of id: String, in window: WindowID) -> ActionState? {
        guard let state = profile(for: window), let byTab = state.states[id] else { return nil }
        let page = app.store.window(window)?.selectedPageID
        let tab = page.flatMap { tabs[$0]?.id }
        return tab.flatMap { byTab[$0] } ?? byTab[ActionState.noTab]
    }

    private func refreshState(_ id: String, in state: ExtensionProfile, tabs asked: [Int]) async {
        guard let probe = probe(id, in: state) else { return }
        guard let answer = await probe.evaluate(ExtensionScripts.actionStates(tabs: asked), timeout: 4) else { return }
        let read = ActionState.parse(answer)
        // A tab that is gone (the page was replaced inside Chromium) is asked about again by its new id.
        for tab in asked where read[tab] == nil { tabs = tabs.filter { $0.value.id != tab } }
        var merged = state.states[id] ?? [:]
        for tab in asked { merged[tab] = nil }
        merged.merge(read) { _, new in new }
        if state.states[id] != merged { state.states[id] = merged }
    }

    private func tick() {
        guard !stopped else { return }
        ticks += 1
        if ticks % 3 == 0 {
            for state in profiles.values {
                let stamp = ExtensionProfile.stamp(state.directory)
                guard stamp != state.diskStamp else { continue }
                state.diskStamp = stamp
                // Chromium writes its preferences often; only a change to the extensions is worth asking about.
                let changed = InstalledExtensions.scan(profile: state.directory) != state.disk
                    || ExtensionProfile.folders(state.directory) != state.folders
                if changed { Task { @MainActor in await refresh(state) } }
            }
        }
        poll()
    }

    /// Reads the pinned buttons for the pages on screen.
    private func poll() {
        guard !stopped, !polling else { return }
        // Behind other apps nothing needs reading; after a few minutes the hidden pages close, which
        // also lets Chromium install waiting extension updates.
        if !NSApp.isActive, ProcessInfo.processInfo.environment["PLINTH_BACKGROUND"] == nil {
            let since = inactiveSince ?? Date()
            inactiveSince = since
            if Date().timeIntervalSince(since) > 5 * 60 {
                profiles.values.forEach { state in
                    state.probes.values.forEach { $0.close() }
                    state.probes = [:]
                }
            }
            return
        }
        inactiveSince = nil
        polling = true
        Task { @MainActor in
            defer { polling = false }
            for controller in app.allControllers where controller.window.isVisible {
                guard let state = profile(for: controller.windowID), state.hasLiveList else { continue }
                let buttons = state.toolbar.filter(\.hasAction)
                guard !buttons.isEmpty else { continue }
                var asked: [Int] = []
                for page in controller.shown { if let tab = await tabID(of: page, in: state) { asked.append(tab) } }
                for item in buttons { await refreshState(item.id, in: state, tabs: asked.isEmpty ? [ActionState.noTab] : asked) }
            }
        }
    }

    // MARK: Clicks

    /// A click on an extension's button (or its row in the menu). `anchor` is the button, in screen
    /// coordinates.
    func activate(_ id: String, in window: WindowID, anchor: NSRect) {
        guard let state = profile(for: window), let item = state.item(id), let parent = app.controller(for: window)?.window
        else { return }
        if popup?.id == id { closePopup(); return }
        if let dismissed, dismissed.id == id, Date().timeIntervalSince(dismissed.at) < 0.6 { self.dismissed = nil; return }
        closePopup()
        Task { @MainActor in
            let page = app.store.window(window)?.selectedPageID
            var tab: Int?
            if let page { tab = await tabID(of: page, in: state) }
            if item.isEnabled, item.hasAction {
                await refreshState(id, in: state, tabs: [tab ?? ActionState.noTab])
            }
            let current = state.states[id]?[tab ?? ActionState.noTab]
            switch ToolbarClick.decide(item, state: current) {
            case .popup(let url):
                openPopup(id, url: url, profile: state.profile, page: page.flatMap { app.pool.existing($0) },
                          from: parent, anchor: anchor)
            case .action:
                guard let page, let tab, let browser = app.pool.existing(page) else {
                    showMenu(for: item, in: window, anchor: anchor)
                    return
                }
                browser.setActsAsActiveWindow(true)
                let result = await probe(id, in: state)?.evaluateInWorker(of: id, ExtensionScripts.click(tab: tab))
                browser.setActsAsActiveWindow(false)
                PCEFRuntime.log("extensions: click \(item.name): \(result as? String ?? "no answer")")
                if result as? String != "clicked" { showMenu(for: item, in: window, anchor: anchor) }
                await refreshState(id, in: state, tabs: [tab])
            case .menu:
                showMenu(for: item, in: window, anchor: anchor)
            }
        }
    }

    // MARK: Popup

    private func openPopup(_ id: String, url: URL, profile: PCEFProfile, page: PCEFBrowser?, from parent: NSWindow,
                           anchor: NSRect) {
        closePopup()
        page?.setActsAsActiveWindow(true)
        let browser = PCEFBrowser(url: url.absoluteString, profile: profile, delegate: self, kind: .extension)
        popup = Popup(id: id, browser: browser, parent: parent,
                      anchor: anchor.offsetBy(dx: -parent.frame.minX, dy: -parent.frame.minY), page: page)
        openPopupID = id
        // CEF makes the window during init, before `popup` was set: place it now.
        if browser.hostWindow != nil { browserHostWindowReady(browser) }
        // A popup that never says its size shows at the starting one.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self, weak browser] in
            if let self, let browser, self.popup?.browser === browser { self.revealPopup() }
        }
        // Click outside or Esc closes it, like a popover. A click in Plinth's own window, its overlay
        // or a page does; clicks in the popup, or in a sign-in window it opened (floating above), don't.
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, let popup = self.popup, let clicked = event.window, clicked !== popup.browser.hostWindow
            else { return event }
            let isPlinth = clicked is OverlayWindow || ["plinth.page", "plinth.devtools.panel"].contains(clicked.identifier?.rawValue)
                || ChromiumApp.shared.allControllers.contains { $0.window === clicked }
            if isPlinth {
                self.dismissed = (popup.id, Date())
                self.closePopup()
            }
            return event
        } as Any)
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53, self?.popup != nil { self?.closePopup(); return nil }
            return event
        } as Any)
    }

    private func layoutPopup() {
        guard let popup, let parent = popup.parent, let host = popup.browser.hostWindow else { return }
        let anchor = popup.anchor.offsetBy(dx: parent.frame.minX, dy: parent.frame.minY)
        let screen = parent.screen?.visibleFrame ?? parent.frame
        let frame = PopupPlacement.frame(content: popup.content, anchor: anchor, screen: screen)
        popup.browser.attach(to: parent, frame: frame, cornerRadius: 12)
        // Above the pages and the overlay, with a shadow like a popover.
        host.hasShadow = true
        host.order(.above, relativeTo: parent.childWindows?.filter { $0 !== host }.last?.windowNumber ?? 0)
    }

    private func revealPopup() {
        guard let popup, !popup.isShown, let host = popup.browser.hostWindow else { return }
        self.popup?.isShown = true
        host.alphaValue = 1
    }

    func closePopup() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        guard let open = popup else { return }
        popup = nil
        openPopupID = nil
        let hadKeyboard = open.browser.hostWindow?.isKeyWindow == true
        open.browser.attach(to: nil, frame: .zero, cornerRadius: 0)
        open.browser.close()
        open.page?.setActsAsActiveWindow(false)
        if hadKeyboard { open.parent?.makeKey() }
        markFrontPage()
    }

    // MARK: Managing

    func setPinned(_ id: String, _ on: Bool, in window: WindowID) {
        profile(for: window)?.setPinned(id, on)
        poll()
    }

    func openOptions(_ id: String, in window: WindowID) {
        guard let url = profile(for: window)?.item(id)?.optionsURL else { return }
        closePopup()
        app.openInNewPage(url, in: window)
        app.controller(for: window)?.window.makeKeyAndOrderFront(nil)
    }

    /// Turns an extension on or off in the profile of every open window (each profile once).
    func setEnabledInEveryProfile(_ id: String, _ on: Bool) {
        var done: [ExtensionProfile] = []
        for controller in app.allControllers {
            guard let state = profile(for: controller.windowID), !done.contains(where: { $0 === state }) else { continue }
            done.append(state)
            let window = controller.windowID
            Task { @MainActor in await setEnabled(id, on, state: state, window: window) }
        }
    }

    func setEnabled(_ id: String, _ on: Bool, in window: WindowID) {
        guard let state = profile(for: window) else { return }
        Task { @MainActor in await setEnabled(id, on, state: state, window: window) }
    }

    /// Closes an extension's own pages before it goes: Chromium would leave each as an empty new tab.
    private func closePages(of id: String, in state: ExtensionProfile) {
        let pages = app.store.windows.filter { profile(for: $0.id) === state }
            .flatMap { $0.sites.flatMap(\.pages) }
            .filter { $0.url.scheme == "chrome-extension" && $0.url.host == id }
        for page in pages { app.store.closePage(page.id) }
    }

    private func setEnabled(_ id: String, _ on: Bool, state: ExtensionProfile, window: WindowID) async {
        if !on {
            if popup?.id == id { closePopup() }
            closePages(of: id, in: state)
            state.probes.removeValue(forKey: id)?.close()
        }
        let result = await manager(of: state).evaluate(ExtensionScripts.setEnabled(id, on), gesture: true, timeout: 5) as? String
        // Chromium may first need an answer of its own (an update asked for more permissions):
        // its extensions page asks.
        if on, result != "ENABLED", let url = URL(string: "chrome://extensions/?id=\(id)") {
            app.openInNewPage(url, in: window)
        }
        await refresh(state)
    }

    /// Asks, then removes the extension from the window's profile.
    func remove(_ id: String, in window: WindowID, confirmed: Bool = false) {
        guard let state = profile(for: window), let item = state.item(id), item.canModify else { return }
        closePopup()
        if !confirmed {
            let alert = NSAlert()
            alert.messageText = "Remove “\(item.name)”?"
            alert.informativeText = "Its settings and the data it saved in Lintel are deleted."
            if let file = item.iconFile, let image = NSImage(contentsOf: file) { alert.icon = image }
            alert.addButton(withTitle: "Remove").hasDestructiveAction = true
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        Task { @MainActor in
            closePages(of: id, in: state)
            // Only a running extension can remove itself without a second prompt from Chromium.
            if !item.isEnabled { await setEnabled(id, true, state: state, window: window) }
            // The page goes with the extension, so there is often no answer: the list says what happened.
            _ = await probe(id, in: state)?.evaluate(ExtensionScripts.uninstallSelf, gesture: true, timeout: 3)
            try? await Task.sleep(for: .milliseconds(500))
            state.probes.removeValue(forKey: id)?.close()
            state.disk.removeAll { $0.id == id }
            await refresh(state)
            if state.item(id) == nil {
                state.forget(id)
            } else if let url = URL(string: "chrome://extensions/?id=\(id)") {
                app.openInNewPage(url, in: window)
            }
        }
    }

    // MARK: PCEFBrowserDelegate (the popup)

    var popupBrowser: PCEFBrowser? { popup?.browser }

    func browserHostWindowReady(_ browser: PCEFBrowser) {
        guard browser === popup?.browser else { return }
        if popup?.isShown == false { browser.hostWindow?.alphaValue = 0 }
        layoutPopup()
        browser.hostWindow?.makeKey()
        browser.focus()
        // The keyboard moving to the popup takes it from the page; the page stays the active one.
        popup?.page?.setActsAsActiveWindow(true)
    }

    func browser(_ browser: PCEFBrowser, preferredSizeChanged size: NSSize) {
        guard browser === popup?.browser, size.width > 0, size.height > 0 else { return }
        popup?.content = size
        layoutPopup()
        revealPopup()
    }

    func browser(_ browser: PCEFBrowser, openURL url: String, disposition: PCEFOpenDisposition, userGesture: Bool) -> Bool {
        // A window it opens (sign-in, say) floats over Plinth and the extension's popup stays put.
        if disposition == .popup { return false }
        // Links open as ordinary pages, and the popup gets out of the way, like a toolbar popup does.
        let target = URL(string: url)
        closePopup()
        if let target { app.openInNewPage(target) }
        return true
    }

    func browserDidClose(_ browser: PCEFBrowser) { if browser === popup?.browser { closePopup() } }
    func browser(_ browser: PCEFBrowser, didChangeTitle title: String) {}
    func browser(_ browser: PCEFBrowser, didChangeAddress address: String) {}
    func browser(_ browser: PCEFBrowser, didChangeFaviconURL url: String?) {}
    func browserLoadingStateChanged(_ browser: PCEFBrowser) {}
    func browser(_ browser: PCEFBrowser, didChangeProgress progress: Double) {}
    func browser(_ browser: PCEFBrowser, shouldNavigateTo url: String, linkClick: Bool, isRedirect: Bool) -> Bool { true }
    func browser(_ browser: PCEFBrowser, fullscreenChanged fullscreen: Bool) {}
    func browser(_ browser: PCEFBrowser, handleKeyEquivalent event: NSEvent) -> Bool {
        NSApp.mainMenu?.performKeyEquivalent(with: event) ?? false
    }
    func browserDidActivate(_ browser: PCEFBrowser) {}
}

extension ChromiumApp {
    /// The CEF profile behind the pages a window is showing, to go with `chromiumProfileDirectory(for:)`:
    /// its space's. A private window's is its page's own.
    func chromiumProfile(for window: WindowID) -> PCEFProfile {
        if store.isPrivate(window: window), let page = store.window(window)?.selectedPageID {
            return pool.profileForPage(page)
        }
        return profileRegistry.profile(store.activeSpace(in: window)?.profile)
    }
}
