import AppKit
import SwiftUI
import PlinthModel
import PlinthPanels
import PlinthSettings

/// Home: what a window shows when it has no page to show. A greeting, a search bar, and the places you
/// go back to (see `HomeView`).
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

/// Home, on the page's sheet. The sky's dawn behind a greeting and the date, a search bar that opens the
/// command bar (as ⌘T does), then the places you go back to most and what was put away last. Those two
/// leave out what is open or pinned (the bar and the sidebar already show it), and private windows have neither.
struct HomeView: View {
    let app: ChromiumApp
    let controller: BrowserWindowController
    let frame: CGRect
    let radius: CGFloat
    let palette: ShellPalette
    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    var body: some View {
        let windowID = controller.windowID
        let accent = app.spaceAccent(in: windowID, scheme)
        let column = min(640, max(260, frame.width - 96))
        let favicons = app.pool.favicons
        let _ = favicons.images.count   // redraw when an icon arrives
        // Only with room for them: a short window keeps the greeting and the search bar.
        let frequent = controller.isPrivate || frame.height < Self.roomForTiles ? []
            : app.store.suggestedPages(limit: Self.tileCount(column), in: windowID)
        let putAway = controller.isPrivate || frame.height < Self.roomForShelf ? []
            : Self.recentlyPutAway(app.store.shelf(in: windowID))
        TimelineView(.everyMinute) { context in
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    LintelMarkView(size: 38).padding(.bottom, 14)
                    Text(Self.greeting(at: context.date))
                        .font(Brand.display(42))
                        .foregroundStyle(palette.primary)
                    Text(Self.dateLine(context.date))
                        .font(Brand.display(14, weight: .medium))
                        .foregroundStyle(palette.secondary)
                        .padding(.top, 4)
                }
                .background { dawn }
                searchBar(width: column, accent: accent).padding(.top, 28)
                if !frequent.isEmpty {
                    section("Frequently visited") {
                        HStack(spacing: Self.tileSpacing) {
                            ForEach(frequent) { result in
                                HomeTile(title: result.title, help: result.subtitle, key: result.key,
                                         icon: favicons.image(for: result.key), tint: favicons.tint(for: result.key),
                                         palette: palette) { controller.submit(.result(result)) }
                            }
                            Spacer(minLength: 0)
                        }
                    }
                    .padding(.top, 44)
                }
                if !putAway.isEmpty {
                    section("Recently put away", trailing: ("Shelf", { app.handle(.openShelf, in: windowID) })) {
                        VStack(spacing: 2) {
                            ForEach(putAway, id: \.1.id) { entry, page in
                                HomeShelfRow(page: page, key: entry.key, shelvedAt: entry.shelvedAt, now: context.date,
                                             icon: favicons.image(for: entry.key), tint: favicons.tint(for: entry.key),
                                             palette: palette) {
                                    controller.submit(.result(SearchResult(id: "home-shelf-\(page.id.raw.uuidString)",
                                                                           target: .shelf(entry: entry.id, page: page.id),
                                                                           title: page.name, subtitle: page.url.host ?? "",
                                                                           key: entry.key)))
                                }
                            }
                        }
                        .padding(5)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(palette.raised))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))
                    }
                    .padding(.top, 32)
                }
            }
            .frame(width: column)
            // A little above the middle, where the command bar opens over it.
            .padding(.bottom, frame.height * (frequent.isEmpty && putAway.isEmpty ? 0.12 : 0.06))
            .animation(.easeOut(duration: 0.15), value: hovered)
        }
        .frame(width: frame.width, height: frame.height)
        .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(palette.raised.opacity(0.6)))
        .offset(x: frame.minX, y: frame.minY)
    }

    /// The brand's sky, faint, behind the greeting: blue above, warming to peach, like the mark's doorway.
    private var dawn: some View {
        let dark = scheme == .dark
        return Ellipse()
            .fill(RadialGradient(colors: [Brand.peach.opacity(dark ? 0.22 : 0.34), Brand.blue.opacity(dark ? 0.07 : 0.08), .clear],
                                 center: UnitPoint(x: 0.5, y: 0.62), startRadius: 0, endRadius: 300))
            .frame(width: 640, height: 300)
            .blur(radius: 30)
            .allowsHitTesting(false)
    }

    /// ⌘T opens the homepage or a blank page when Settings says so; ⌘L always searches.
    private var shortcut: String { NewPageAction.decide(app.settings.value) == .commandBar ? "⌘T" : "⌘L" }

    private func searchBar(width: CGFloat, accent: Color) -> some View {
        Button { controller.openHomeSearch() } label: {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass").font(.system(size: 15, weight: .semibold))
                Text("Search or enter an address").font(.system(size: 15))
                Spacer(minLength: 12)
                Text(shortcut).font(.system(size: 12, weight: .medium, design: .rounded)).foregroundStyle(palette.tertiary)
            }
            .foregroundStyle(palette.secondary)
            .padding(.horizontal, 20)
            .frame(width: width, height: 52)
            .background(Capsule().fill(palette.raised))
            .overlay(Capsule().strokeBorder(hovered ? accent.opacity(0.6) : palette.hairline, lineWidth: 1))
            .shadow(color: palette.pageShadow.opacity(hovered ? 0.9 : 0.5), radius: hovered ? 14 : 8, y: 3)
            .contentShape(Capsule())
        }
        .buttonStyle(PressStyle(scale: 0.98))
        .onHover { hovered = $0 }
        .help("Search or enter an address (\(shortcut))")
    }

    private func section<Content: View>(_ title: String, trailing: (String, () -> Void)? = nil,
                                         @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title).font(Brand.display(11, weight: .bold)).tracking(0.8).textCase(.uppercase)
                    .foregroundStyle(palette.tertiary)
                Spacer()
                if let (label, action) = trailing {
                    Button(action: action) {
                        HStack(spacing: 3) {
                            Text(label)
                            Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                        }
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.secondary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle(scale: 0.94))
                }
            }
            .padding(.horizontal, 4)
            content()
        }
    }

    static let tileWidth: CGFloat = 96
    static let tileSpacing: CGFloat = 8
    /// Window heights below which Home leaves out the tiles, and then the shelf too.
    static let roomForTiles: CGFloat = 440
    static let roomForShelf: CGFloat = 620

    /// As many tiles as fit across the column, at most eight.
    nonisolated static func tileCount(_ column: CGFloat) -> Int {
        max(0, min(8, Int((column + tileSpacing) / (tileWidth + tileSpacing))))
    }

    /// The newest three shelf entries, each with its first page.
    nonisolated static func recentlyPutAway(_ shelf: [ShelfEntry]) -> [(ShelfEntry, Page)] {
        shelf.sorted { $0.shelvedAt > $1.shelvedAt }.compactMap { entry in entry.pages.first.map { (entry, $0) } }
            .prefix(3).map { $0 }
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

    /// "Thursday 3 December", in British English like the rest of the app.
    nonisolated static func dateLine(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.setLocalizedDateFormatFromTemplate("EEEEdMMMM")
        return formatter.string(from: date)
    }
}

/// A place on Home: the site's icon on its colour, and its name.
struct HomeTile: View {
    let title: String
    let help: String
    let key: SiteKey
    let icon: NSImage?
    let tint: Color
    let palette: ShellPalette
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                SiteIconView(key: key, name: title, image: icon, size: 24)
                    .frame(width: 54, height: 54)
                    .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(tint.opacity(hovered ? 0.26 : 0.17)))
                    .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(hovered ? palette.primary : palette.secondary)
                    .lineLimit(1).truncationMode(.tail)
                    .frame(width: HomeView.tileWidth - 8)
            }
            .padding(.vertical, 8)
            .frame(width: HomeView.tileWidth)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(hovered ? palette.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.95))
        .onHover { hovered = $0 }
        .help(help)
        .animation(.easeOut(duration: 0.12), value: hovered)
    }
}

/// A page put away, on Home: choosing it brings it back from the shelf.
struct HomeShelfRow: View {
    let page: Page
    let key: SiteKey
    let shelvedAt: Date
    let now: Date
    let icon: NSImage?
    let tint: Color
    let palette: ShellPalette
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                SiteIconView(key: key, name: page.name, image: icon, size: 14)
                    .frame(width: 26, height: 26)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tint.opacity(0.18)))
                Text(page.name).font(.system(size: 13, weight: .medium)).foregroundStyle(palette.primary).lineLimit(1)
                Text(SidebarView.addressParts(page.url).0).font(.system(size: 12)).foregroundStyle(palette.tertiary).lineLimit(1)
                Spacer(minLength: 8)
                Text(Self.ago(shelvedAt, now: now)).font(.system(size: 11.5)).foregroundStyle(palette.tertiary)
            }
            .padding(.horizontal, 8)
            .frame(height: 38)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(hovered ? palette.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.99))
        .onHover { hovered = $0 }
        .help("Bring back \(page.url.absoluteString)")
        .animation(.easeOut(duration: 0.12), value: hovered)
    }

    /// "2 hr ago", "yesterday".
    nonisolated static func ago(_ date: Date, now: Date) -> String {
        if now.timeIntervalSince(date) < 60 { return "just now" }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.unitsStyle = .short
        formatter.dateTimeStyle = .named
        return formatter.localizedString(for: date, relativeTo: now)
    }
}
