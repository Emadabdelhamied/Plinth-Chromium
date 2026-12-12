import AppKit
import SwiftUI
import PlinthCEF
import PlinthModel
import PlinthStore

/// What the space editor holds until it is saved.
struct SpaceDraft: Equatable {
    enum ProfileChoice: Equatable, Hashable {
        case standard
        case existing(ProfileID)
        case new
    }

    /// nil while the space is being made.
    var id: SpaceID?
    var name = ""
    var icon = "circle.fill"
    var colours: [String] = []
    var profile = ProfileChoice.standard
    var newProfileName = ""
    /// Websites that open here, as typed: separated by commas, spaces or new lines.
    var domains = ""
    var apps: [String] = []

    init() {}

    init(_ space: Space) {
        id = space.id
        name = space.name
        icon = space.icon
        colours = space.colours
        profile = space.profile.map(ProfileChoice.existing) ?? .standard
        domains = space.linkDomains.joined(separator: ", ")
        apps = space.linkApps
    }

    /// A new space starts with the first symbol and colour nobody is using.
    static func fresh(among spaces: [Space]) -> SpaceDraft {
        var draft = SpaceDraft()
        draft.name = "Space \(spaces.count + 1)"
        let icons = Set(spaces.map(\.icon))
        draft.icon = SpaceStyle.symbols.dropFirst().first { !icons.contains($0) } ?? "circle.fill"
        let colours = Set(spaces.flatMap(\.colours))
        draft.colours = [SpaceStyle.swatches.first { !colours.contains($0.hex) }?.hex ?? SpaceStyle.swatches[0].hex]
        return draft
    }

    var domainList: [String] {
        domains.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init)
    }

    var canSave: Bool { !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

extension ChromiumApp {
    // MARK: Setup

    /// Turns spaces on (the first launch makes "Home" from what is there) and clears away the
    /// folders of profiles deleted before.
    func setUpSpaces() {
        store.enableSpaces(name: "Home", icon: "house.fill")
        let done = profileRegistry.removeFolders(of: prefs.value.profilesToRemove, keeping: store.profiles.map(\.id))
        if !done.isEmpty { prefs.update { $0.profilesToRemove.subtract(done) } }
    }

    func spaceAccent(in window: WindowID?, _ scheme: ColorScheme) -> Color {
        if let window, let hex = store.activeSpace(in: window)?.colours.first,
           let colour = SpaceStyle.accent(hex, dark: scheme == .dark) {
            return colour
        }
        return accent(scheme)
    }

    func spaceTint(in window: WindowID, _ scheme: ColorScheme) -> SpaceTint {
        SpaceTint(store.activeSpace(in: window), scheme: scheme)
    }

    /// A mini window uses the profile of the space in front, so its page can move there.
    var miniWindowProfile: PCEFProfile {
        profileRegistry.profile(keyWindowID.flatMap { store.activeSpace(in: $0)?.profile })
    }

    // MARK: Switching

    func switchSpace(_ id: SpaceID, in window: WindowID) {
        guard let controller = controller(for: window), let current = store.window(window)?.spaceID, current != id,
              let from = store.spaces.firstIndex(where: { $0.id == current }),
              let to = store.spaces.firstIndex(where: { $0.id == id }) else { return }
        controller.chrome.spaceDirection = to > from ? 1 : -1
        controller.dismissPanel()
        controller.closePeek()
        withAnimation(.spring(response: 0.34, dampingFraction: 0.9)) { store.switchSpace(id, in: window) }
        controller.refreshContent()
        controller.focusPage()
    }

    /// The space before (-1) or after (+1), wrapping round.
    func switchSpace(offset: Int, in window: WindowID) {
        guard store.spaces.count > 1, let current = store.window(window)?.spaceID,
              let i = store.spaces.firstIndex(where: { $0.id == current }) else { return }
        let n = store.spaces.count
        switchSpace(store.spaces[((i + offset) % n + n) % n].id, in: window)
    }

    /// The store changed which space a window shows, or a space's look, pins or profile.
    func spaceDidChange(in window: WindowID) {
        guard let controller = controller(for: window) else { return }
        extensions.closePopup()
        controller.refreshContent()
    }

    /// The browser window to act on from Settings: the front one, or any that isn't private.
    func keyController(excludingPrivate: Bool) -> BrowserWindowController? {
        if let key = keyController, !excludingPrivate || !key.isPrivate { return key }
        return allControllers.first { !$0.isPrivate }
    }

    /// Moves a window to a space on the profile in the folder at `path`, unless it is on one already.
    func showSpace(onProfileAt path: String?, in window: WindowID) {
        guard let path, let profile = profileRegistry.id(ofPath: path), !store.isPrivate(window: window),
              store.activeSpace(in: window)?.profile != profile,
              let space = store.spaces.first(where: { $0.profile == profile }) else { return }
        switchSpace(space.id, in: window)
    }

    // MARK: Editing

    func newSpace(in window: WindowID) {
        guard !store.isPrivate(window: window) else { return }
        controller(for: window)?.showPanel(.space(nil))
    }

    func editSpace(_ id: SpaceID, in window: WindowID) {
        guard !store.isPrivate(window: window) else { return }
        controller(for: window)?.showPanel(.space(id))
    }

    /// Saves the editor: a new space is made and shown.
    func saveSpace(_ draft: SpaceDraft, in window: WindowID) {
        guard draft.canSave else { return }
        let profile: ProfileID? = switch draft.profile {
        case .standard: nil
        case .existing(let id): id
        case .new: store.createProfile(name: draft.newProfileName.isEmpty ? draft.name : draft.newProfileName)
        }
        let id: SpaceID
        if let existing = draft.id, var space = store.space(existing) {
            id = existing
            space.name = draft.name
            space.icon = draft.icon
            space.colours = draft.colours
            space.profile = profile
            space.linkDomains = draft.domainList
            space.linkApps = draft.apps
            store.updateSpace(space)
        } else {
            id = store.createSpace(name: draft.name, icon: draft.icon, colours: draft.colours, profile: profile)
            if var space = store.space(id) {
                space.linkDomains = draft.domainList
                space.linkApps = draft.apps
                store.updateSpace(space)
            }
        }
        controller(for: window)?.dismissPanel()
        if draft.id == nil { switchSpace(id, in: window) }
    }

    func confirmDeleteSpace(_ id: SpaceID) {
        guard store.spaces.count > 1, let space = store.space(id),
              let index = store.spaces.firstIndex(where: { $0.id == id }) else { return }
        let destination = store.spaces[index == 0 ? 1 : index - 1]
        let alert = NSAlert()
        alert.messageText = "Delete “\(space.name)”?"
        alert.informativeText = "Its pages and pins go to the shelf in “\(destination.name)”."
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        for controller in allControllers { controller.dismissPanel() }
        store.deleteSpace(id, movingTo: destination.id)
    }

    func confirmDeleteProfile(_ id: ProfileID) {
        guard let profile = store.profile(id), !store.spaces.contains(where: { $0.profile == id }) else { return }
        let alert = NSAlert()
        alert.messageText = "Delete the profile “\(profile.name)”?"
        alert.informativeText = "Its cookies, sign-ins, history, saved passwords and extensions are removed from this Mac."
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        deleteProfile(id)
    }

    /// The folder goes at the next launch: Chromium may still hold it now.
    func deleteProfile(_ id: ProfileID) {
        guard store.deleteProfile(id) else { return }
        extensions.forgetProfile(at: profileRegistry.directory(id))
        passwords.removeProfile(id)
        prefs.update { $0.profilesToRemove.insert(id.raw) }
    }

    // MARK: Where links open

    /// The bundle identifier of the app that asked for the link being opened now.
    static func linkSender() -> String? {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              let pid = event.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value, pid > 0 else { return nil }
        return NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
    }

    /// Opens a link from another app in the space that claims it. False when none does.
    func openInClaimingSpace(_ url: URL, from app: String?) -> Bool {
        guard let space = store.space(forLink: url, fromApp: app) else { return false }
        let window = keyWindowID.flatMap { store.isPrivate(window: $0) ? nil : $0 }
            ?? store.windows.first { !$0.isPrivate }?.id
            ?? store.createWindow()
        showController(for: window, opensNewPage: false)
        switchSpace(space, in: window)
        // A new window's command bar would sit over the page.
        controller(for: window)?.dismissPanel()
        store.openPage(url: url, in: window, select: true, opener: nil)
        NSApp.activate()
        return true
    }

    // MARK: Menu actions

    private var spaceWindow: WindowID? {
        guard keyMiniWindow == nil, let id = keyWindowID, !store.isPrivate(window: id) else { return nil }
        return id
    }

    @objc func menuNewSpace(_ sender: Any?) { if let w = spaceWindow { newSpace(in: w) } }
    @objc func menuEditSpace(_ sender: Any?) {
        if let w = spaceWindow, let space = store.window(w)?.spaceID { editSpace(space, in: w) }
    }
    @objc func menuDeleteSpace(_ sender: Any?) {
        if let w = spaceWindow, let space = store.window(w)?.spaceID { confirmDeleteSpace(space) }
    }
    @objc func menuNextSpace(_ sender: Any?) { if let w = spaceWindow { switchSpace(offset: 1, in: w) } }
    @objc func menuPreviousSpace(_ sender: Any?) { if let w = spaceWindow { switchSpace(offset: -1, in: w) } }
    @objc func menuSpaceNumbered(_ sender: NSMenuItem) {
        guard let w = spaceWindow, store.spaces.indices.contains(sender.tag - 1) else { return }
        switchSpace(store.spaces[sender.tag - 1].id, in: w)
    }
    @objc func menuMovePageToSpace(_ sender: NSMenuItem) {
        guard let w = spaceWindow, let target = sender.representedObject as? UUID,
              let page = shownSelection(in: w) else { return }
        if let pin = store.pins.first(where: { $0.page.id == page }) {
            store.movePin(pin.id, toSpace: SpaceID(target))
        } else {
            store.movePage(page, toSpace: SpaceID(target))
        }
    }
    @objc func menuMoveSiteToSpace(_ sender: NSMenuItem) {
        guard let w = spaceWindow, let target = sender.representedObject as? UUID,
              let state = store.window(w), let page = shownSelection(in: w), let site = state.site(containing: page) else { return }
        store.moveSite(site.id, toSpace: SpaceID(target))
    }

    func canUseSpaceMenu(_ item: NSMenuItem) -> Bool {
        guard let w = spaceWindow else { return false }
        switch item.action {
        case #selector(menuDeleteSpace(_:)), #selector(menuNextSpace(_:)), #selector(menuPreviousSpace(_:)):
            return store.spaces.count > 1
        case #selector(menuSpaceNumbered(_:)):
            return store.spaces.indices.contains(item.tag - 1)
        case #selector(menuMovePageToSpace(_:)), #selector(menuMoveSiteToSpace(_:)):
            return shownSelection(in: w) != nil
        default:
            return true
        }
    }
}

/// The Spaces menu. The numbered items are always there, so ⌃1–⌃9 work; their names follow the spaces.
@MainActor
final class SpacesMenu: NSObject, NSMenuDelegate {
    static let title = "Spaces"
    unowned let app: ChromiumApp
    private var numbered: [NSMenuItem] = []
    private let movePage = NSMenuItem(title: "Move Page to Space", action: nil, keyEquivalent: "")
    private let moveSite = NSMenuItem(title: "Move Site to Space", action: nil, keyEquivalent: "")

    init(app: ChromiumApp) { self.app = app }

    func build() -> NSMenu {
        let menu = NSMenu(title: Self.title)
        func add(_ title: String, _ action: Selector, _ key: String, _ modifiers: NSEvent.ModifierFlags = []) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.target = app
            menu.addItem(item)
            return item
        }
        _ = add("New Space…", #selector(ChromiumApp.menuNewSpace(_:)), "")
        _ = add("Edit This Space…", #selector(ChromiumApp.menuEditSpace(_:)), "")
        _ = add("Delete This Space…", #selector(ChromiumApp.menuDeleteSpace(_:)), "")
        menu.addItem(.separator())
        let arrow = { (key: Int) in String(UnicodeScalar(key)!) }
        _ = add("Next Space", #selector(ChromiumApp.menuNextSpace(_:)), arrow(NSRightArrowFunctionKey), [.command, .option])
        _ = add("Previous Space", #selector(ChromiumApp.menuPreviousSpace(_:)), arrow(NSLeftArrowFunctionKey), [.command, .option])
        menu.addItem(.separator())
        numbered = (1...9).map { n in
            let item = add("Space \(n)", #selector(ChromiumApp.menuSpaceNumbered(_:)), "\(n)", [.control])
            item.tag = n
            item.allowsKeyEquivalentWhenHidden = true
            return item
        }
        menu.addItem(.separator())
        menu.addItem(movePage)
        menu.addItem(moveSite)
        menu.delegate = self
        menuNeedsUpdate(menu)
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let spaces = app.store?.spaces ?? []
        let current = app.keyWindowID.flatMap { app.store.window($0)?.spaceID }
        for (i, item) in numbered.enumerated() {
            item.isHidden = i >= spaces.count
            item.title = i < spaces.count ? spaces[i].name : "Space \(i + 1)"
            item.state = i < spaces.count && spaces[i].id == current ? .on : .off
        }
        fill(movePage, #selector(ChromiumApp.menuMovePageToSpace(_:)), spaces.filter { $0.id != current })
        fill(moveSite, #selector(ChromiumApp.menuMoveSiteToSpace(_:)), spaces.filter { $0.id != current })
    }

    private func fill(_ parent: NSMenuItem, _ action: Selector, _ spaces: [Space]) {
        let sub = NSMenu(title: parent.title)
        for space in spaces {
            let item = NSMenuItem(title: space.name, action: action, keyEquivalent: "")
            item.target = app
            item.representedObject = space.id.raw
            sub.addItem(item)
        }
        parent.submenu = sub
        parent.isHidden = spaces.isEmpty
    }
}
