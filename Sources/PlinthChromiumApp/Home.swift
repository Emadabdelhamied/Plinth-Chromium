import SwiftUI
import PlinthModel

/// Home: what a window shows when it has no page to show. A greeting and a search bar, nothing else.
///
/// A window has no page when the store has nothing selected (its last page was closed). It is also on
/// Home after the tab of the pin it was showing is closed with nothing else open: the store can't select
/// nothing while a pin is selected, so the pin stays selected there and Home hides it (`homeHides`) until
/// a page is chosen. Everything that acts on "the page you're on" asks `shownSelection(in:)`.
extension ChromiumApp {
    /// The page the window shows: the store's selection, or nil on Home.
    func shownSelection(in window: WindowID) -> PageID? {
        guard let selected = store.window(window)?.selectedPageID else { return nil }
        return homeHides[window] == selected ? nil : selected
    }

    /// Home is hiding the store's selection in this window.
    func isOnHome(_ window: WindowID) -> Bool {
        guard let hidden = homeHides[window] else { return false }
        return store.window(window)?.selectedPageID == hidden
    }

    /// Shows Home in the window instead of its selected page. With nothing selected it already is.
    func goHome(in window: WindowID) {
        guard let selected = store.window(window)?.selectedPageID else { return }
        homeHides[window] = selected
        controller(for: window)?.refreshContent()
    }

    /// Shows the window's selected page again.
    func leaveHome(_ window: WindowID) {
        guard homeHides.removeValue(forKey: window) != nil else { return }
        controller(for: window)?.refreshContent()
    }

    /// Forgets Home once the store has selected another page, so choosing the hidden page later shows it.
    func dropStaleHome(_ window: WindowID) {
        if let hidden = homeHides[window], store.window(window)?.selectedPageID != hidden { homeHides[window] = nil }
    }

    /// At launch. "Fresh start" (Settings → Startup & Pages) puts the last session away, as the Mac app
    /// does: every space's pages go to the shelf, one window stays, and it opens on Home with no page
    /// loaded. "Last session" brings back Home in the windows that were on it at quit.
    func setUpHomeAtLaunch(freshStart: Bool) {
        let onHome = prefs.value.windowsOnHome
        if !onHome.isEmpty { prefs.update { $0.windowsOnHome = [] } }
        guard freshStart else {
            for raw in onHome { goHome(in: WindowID(raw)) }
            return
        }
        let normal = store.windows.filter { !$0.isPrivate }
        for window in normal.dropFirst() { store.closeWindow(window.id) }
        guard let first = normal.first?.id else { return }
        // The shelf takes only the space on screen, so each space with pages is shown in turn.
        let showing = store.window(first)?.spaceID
        for tabs in store.window(first)?.parked ?? [] where !tabs.sites.isEmpty {
            store.switchSpace(tabs.space, in: first)
            for site in store.window(first)?.sites ?? [] { store.shelve(site: site.id) }
        }
        if let showing, store.window(first)?.spaceID != showing { store.switchSpace(showing, in: first) }
        for site in store.window(first)?.sites ?? [] { store.shelve(site: site.id) }
        goHome(in: first)
    }

    /// At quit: the windows on Home, so that "Last session" opens them on Home rather than on the page under it.
    func saveHomeForNextLaunch() {
        let onHome = Set(homeHides.keys.filter(isOnHome).map(\.raw))
        prefs.update { $0.windowsOnHome = onHome }
    }
}

/// Home, on the page's sheet: a greeting, and a search bar that opens the command bar (as ⌘T does).
struct HomeView: View {
    let app: ChromiumApp
    let controller: BrowserWindowController
    let frame: CGRect
    let radius: CGFloat
    let palette: ShellPalette
    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    var body: some View {
        let accent = app.spaceAccent(in: controller.windowID, scheme)
        TimelineView(.everyMinute) { context in
            VStack(spacing: 26) {
                Text(Self.greeting(at: context.date))
                    .font(Brand.display(40))
                    .foregroundStyle(palette.primary)
                Button { controller.openCommandBar(newPage: true) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "magnifyingglass").font(.system(size: 15, weight: .semibold))
                        Text("Search or enter an address").font(.system(size: 15))
                        Spacer(minLength: 12)
                        Text("⌘T").font(.system(size: 12, weight: .medium, design: .rounded)).foregroundStyle(palette.tertiary)
                    }
                    .foregroundStyle(palette.secondary)
                    .padding(.horizontal, 20)
                    .frame(width: min(560, max(260, frame.width - 96)), height: 52)
                    .background(Capsule().fill(palette.raised))
                    .overlay(Capsule().strokeBorder(hovered ? accent.opacity(0.6) : palette.hairline, lineWidth: 1))
                    .shadow(color: palette.pageShadow.opacity(hovered ? 0.9 : 0.5), radius: hovered ? 14 : 8, y: 3)
                    .contentShape(Capsule())
                }
                .buttonStyle(PressStyle(scale: 0.98))
                .onHover { hovered = $0 }
                .help("Search or enter an address (⌘T)")
            }
            // A little above the middle, where the command bar opens over it.
            .padding(.bottom, frame.height * 0.12)
            .animation(.easeOut(duration: 0.15), value: hovered)
        }
        .frame(width: frame.width, height: frame.height)
        .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(palette.raised.opacity(0.6)))
        .offset(x: frame.minX, y: frame.minY)
    }

    static func greeting(at date: Date) -> String { greeting(hour: Calendar.current.component(.hour, from: date)) }

    /// "Good morning" from five until noon, "Good afternoon" until six, "Good evening" after.
    nonisolated static func greeting(hour: Int) -> String {
        switch hour {
        case 5..<12: "Good morning"
        case 12..<18: "Good afternoon"
        default: "Good evening"
        }
    }
}
