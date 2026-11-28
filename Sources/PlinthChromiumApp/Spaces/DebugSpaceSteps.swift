import AppKit
import PlinthModel

/// Scripted checks for spaces: `spaces` logs them; `space new <name>` · `space switch <n>` ·
/// `space next|prev` · `space move <n>` (the current site) · `space profile <name>` (a new profile for this
/// space) · `space colour <hex> [hex]` · `space icon <icon>` · `space domains <list>` · `space editor [new]` ·
/// `space save <name>` (saves a fresh draft) · `space delete <n>` · `sharepin` (the first pin) ·
/// `link <url> [bundle id]` (a link from another app).
/// `render <png>` draws Plinth's own views (not the pages) to a file, which works with the screen locked;
/// `render <png> settings` draws the Settings window.
extension DebugSteps {
    static func runSpaces(_ command: String, _ arg: String, _ app: ChromiumApp) -> Bool {
        let store = app.store!
        guard let window = app.keyWindowID ?? store.windows.first?.id else { return false }
        let parts = arg.split(separator: " ", maxSplits: 1).map(String.init)
        let verb = parts.first ?? ""
        let rest = parts.count > 1 ? parts[1] : ""
        func numbered(_ text: String) -> SpaceID? {
            Int(text).flatMap { store.spaces.indices.contains($0 - 1) ? store.spaces[$0 - 1].id : nil }
        }
        var current: Space? { store.activeSpace(in: window) }
        func change(_ body: (inout Space) -> Void) {
            guard var space = current else { return }
            body(&space)
            store.updateSpace(space)
        }
        switch command {
        case "spaces":
            logSpaces(app, window)
        case "space":
            switch verb {
            case "new":
                let id = store.createSpace(name: rest, icon: "briefcase.fill", colours: [SpaceStyle.swatches[6].hex])
                app.switchSpace(id, in: window)
            case "switch": if let id = numbered(rest) { app.switchSpace(id, in: window) }
            case "next": app.switchSpace(offset: 1, in: window)
            case "prev": app.switchSpace(offset: -1, in: window)
            case "move":
                if let id = numbered(rest), let page = store.window(window)?.selectedPageID,
                   let site = store.window(window)?.site(containing: page) { store.moveSite(site.id, toSpace: id) }
            case "profile":
                let profile = store.profiles.first { $0.name == rest }?.id ?? store.createProfile(name: rest)
                change { $0.profile = profile }
            case "colour": change { $0.colours = rest.split(separator: " ").map(String.init) }
            case "icon": change { $0.icon = rest }
            case "domains": change { $0.linkDomains = rest.split(separator: " ").map(String.init) }
            case "editor":
                if rest == "new" { app.newSpace(in: window) } else if let id = current?.id { app.editSpace(id, in: window) }
            case "save":
                var draft = SpaceDraft.fresh(among: store.spaces)
                draft.name = rest
                app.saveSpace(draft, in: window)
            case "delete": if let id = numbered(rest) { store.deleteSpace(id) }
            default: log("unknown space step \(verb)")
            }
        case "render":
            let target = verb
            let wanted: [NSWindow] = rest == "settings"
                ? [SettingsWindowController.shared?.window].compactMap { $0 }
                : app.controller(for: window).map { [$0.window, $0.overlay] } ?? []
            log(render(wanted, to: URL(fileURLWithPath: target)) ? "rendered \(target)" : "render failed")
        case "sharepin":
            if let pin = store.pins.first { store.setPinShared(pin.id, !pin.isShared) }
        case "link":
            if let url = URL(string: verb) { app.openFromOtherApp(url, from: rest.isEmpty ? nil : rest) }
        case "swipe":
            app.switchSpace(offset: verb == "right" ? -1 : 1, in: window)
        default:
            return false
        }
        return true
    }

    /// The windows' own views, bottom first, composited on the first one's bounds.
    private static func render(_ windows: [NSWindow], to url: URL) -> Bool {
        guard let base = windows.first, let content = base.contentView else { return false }
        let size = content.bounds.size
        let image = NSImage(size: size)
        image.lockFocus()
        for window in windows {
            guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            rep.draw(in: NSRect(x: window.frame.minX - base.frame.minX, y: window.frame.minY - base.frame.minY,
                                width: view.bounds.width, height: view.bounds.height),
                     from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        }
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        else { return false }
        return (try? png.write(to: url)) != nil
    }

    private static func logSpaces(_ app: ChromiumApp, _ window: WindowID) {
        let store = app.store!
        let state = store.window(window)
        for (i, space) in store.spaces.enumerated() {
            let here = space.id == state?.spaceID
            let sites = here ? state?.sites ?? [] : state?.parked.first { $0.space == space.id }?.sites ?? []
            let pins = store.pins(visibleIn: space.id).map(\.name)
            let shelf = store.shelf.filter { $0.space == space.id }.map(\.name)
            log("space \(i + 1)\(here ? "*" : "") \(space.name) icon=\(space.icon) colours=\(space.colours) "
                + "profile=\(store.profile(space.profile)?.name ?? "Default") pins=\(pins) "
                + "pages=\(sites.flatMap(\.pages).map { $0.url.absoluteString }) shelf=\(shelf)")
        }
        let loaded = app.pool.allBrowsers.map { "\($0.profile.path.map { ($0 as NSString).lastPathComponent } ?? "private")" }
        log("browsers by profile: \(loaded.sorted()) problems=\(store.checkInvariants())")
    }
}
