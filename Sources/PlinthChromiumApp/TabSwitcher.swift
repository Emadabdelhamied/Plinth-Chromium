import AppKit
import Observation
import SwiftUI
import PlinthModel
import PlinthPanels

/// ⌃Tab: the pages used last, as ⌘Tab shows apps. Hold Control and press Tab to move along, ⇧ to go
/// back, let go of Control to switch, Escape to stay. A quick ⌃Tab goes straight to the page used
/// before this one without showing anything. Pure, so it can be tested.
struct RecentSwitch: Equatable {
    /// How many pages the switcher shows, the current one included.
    static let limit = 5

    /// Most recently used first. The page on screen (if any) comes first whatever its use.
    private(set) var pages: [PageID]
    private(set) var index: Int

    /// The pages in use order. `current` is the one on screen, nil on Home.
    static func order(_ pages: [Page], current: PageID?, limit: Int = limit) -> [PageID] {
        var ids = pages.sorted { $0.usage.lastUsed > $1.usage.lastUsed }.map(\.id)
        if let current, let at = ids.firstIndex(of: current) { ids.insert(ids.remove(at: at), at: 0) }
        return Array(ids.prefix(limit))
    }

    /// Starts on the page before the current one (or the last with ⇧). nil when there is nowhere to go.
    init?(pages: [PageID], current: PageID?, backwards: Bool) {
        let hasCurrent = current != nil && pages.first == current
        guard pages.count > (hasCurrent ? 1 : 0) else { return nil }
        self.pages = pages
        if backwards { index = pages.count - 1 } else { index = hasCurrent ? 1 : 0 }
    }

    mutating func step(backwards: Bool) {
        index = (index + (backwards ? -1 : 1) + pages.count) % pages.count
    }

    var target: PageID { pages[index] }
}

/// What the switcher's window draws.
@MainActor
@Observable
final class SwitcherModel {
    struct Item: Identifiable, Equatable {
        let id: PageID
        let key: SiteKey
        let name: String
        let site: String
    }

    var items: [Item] = []
    var index = 0
}

/// Watches the keyboard for ⌃Tab in a browser window and runs the switcher there.
@MainActor
final class TabSwitcher {
    private unowned let app: ChromiumApp
    private var monitor: Any?
    private var running: (window: WindowID, state: RecentSwitch)?
    private let model = SwitcherModel()
    private var panel: SwitcherWindow?
    private var showTask: DispatchWorkItem?
    /// A quick ⌃Tab switches without the panel ever flashing up.
    private let showDelay: TimeInterval = 0.12

    init(app: ChromiumApp) { self.app = app }

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self else { return event }
            return self.handle(event) ? nil : event
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish(switching: false) }
        }
    }

    var isShowing: Bool { panel?.isVisible == true }
    var debugState: String {
        guard let running else { return "idle" }
        let names = running.state.pages.map { app.store.page($0)?.name ?? "?" }
        return "pages=\(names) on=\(names[running.state.index]) shown=\(isShowing)"
    }

    /// True when the event was the switcher's.
    private func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.type == .flagsChanged {
            if running != nil, !flags.contains(.control) { finish(switching: true) }
            return false
        }
        if running != nil, event.keyCode == 53 { finish(switching: false); return true }   // Escape
        guard event.keyCode == 48, flags.contains(.control), flags.isDisjoint(with: [.command, .option]) else { return false }
        return press(backwards: flags.contains(.shift))
    }

    /// ⌃Tab (or ⌃⇧Tab): starts the switcher in the browser window in front (or `window`), or moves it along.
    @discardableResult
    func press(backwards: Bool, in window: WindowID? = nil) -> Bool {
        if var current = running {
            current.state.step(backwards: backwards)
            running = current
            model.index = current.state.index
            return true
        }
        guard let window = window ?? frontBrowserWindow else { return false }
        let store = app.store!
        let shown = app.shownSelection(in: window)
        let pins = store.pins(in: window).map(\.page).filter { app.pool.isOpen($0.id) || $0.id == shown }
        let pages = (store.window(window)?.sites.flatMap(\.pages) ?? []) + pins
        let order = RecentSwitch.order(pages, current: shown)
        guard let state = RecentSwitch(pages: order, current: shown, backwards: backwards) else { return true }
        running = (window, state)
        model.items = order.compactMap { id in
            let page = pages.first { $0.id == id }!
            let key = app.identity.key(for: page.url)
            return SwitcherModel.Item(id: id, key: key, name: page.name.isEmpty ? key.host : page.name, site: key.host)
        }
        model.index = state.index
        let show = DispatchWorkItem { [weak self] in self?.showPanel() }
        showTask = show
        DispatchQueue.main.asyncAfter(deadline: .now() + showDelay, execute: show)
        return true
    }

    /// Ends the switcher, going to the chosen page or staying.
    func finish(switching: Bool) {
        guard let current = running else { return }
        running = nil
        showTask?.cancel()
        showTask = nil
        hidePanel()
        if switching { app.choose(current.state.target, in: current.window) }
    }

    /// The browser window the keyboard is in (a page, the overlay or the window itself); not Settings or a mini window.
    private var frontBrowserWindow: WindowID? {
        guard let key = NSApp.keyWindow else { return nil }
        let top = key.parent ?? key
        return app.allControllers.first { $0.window === top }?.windowID
    }

    private func showPanel() {
        guard let running, let controller = app.controller(for: running.window) else { return }
        let panel = self.panel ?? makePanel()
        guard let host = panel.contentView else { return }
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        let frame = controller.window.frame
        panel.setFrame(NSRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2,
                              width: size.width, height: size.height), display: true)
        if panel.parent !== controller.window { controller.window.addChildWindow(panel, ordered: .above) }
        panel.orderFront(nil)
    }

    private func hidePanel() {
        guard let panel else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    private func makePanel() -> SwitcherWindow {
        let panel = SwitcherWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: SwitcherView(model: model, app: app) { [weak self] index in
            guard let self, var current = self.running else { return }
            while current.state.index != index { current.state.step(backwards: false) }
            self.running = current
            self.finish(switching: true)
        })
        host.sizingOptions = [.intrinsicContentSize]
        panel.contentView = host
        self.panel = panel
        return panel
    }
}

/// The switcher's window never takes the keyboard, so Control's release still reaches the app.
final class SwitcherWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct SwitcherView: View {
    let model: SwitcherModel
    let app: ChromiumApp
    let choose: (Int) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = PanelPalette(scheme)
        let accent = app.accent(scheme)
        HStack(spacing: 8) {
            ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                let on = index == model.index
                VStack(spacing: 8) {
                    SiteIconView(key: item.key, name: item.name, image: app.pool.favicons.image(for: item.key), size: 32)
                    Text(item.name)
                        .font(.system(size: 12, weight: on ? .semibold : .regular))
                        .foregroundStyle(palette.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .frame(height: 30, alignment: .top)
                    Text(item.site)
                        .font(.system(size: 10))
                        .foregroundStyle(palette.tertiary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 12)
                .frame(width: 118)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(on ? accent.opacity(0.16) : .clear))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(on ? accent : .clear, lineWidth: 2))
                .contentShape(Rectangle())
                .onTapGesture { choose(index) }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(palette.surface))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(palette.border, lineWidth: 1))
        .shadow(color: palette.shadow, radius: 18, y: 8)
        .padding(28)
    }
}
