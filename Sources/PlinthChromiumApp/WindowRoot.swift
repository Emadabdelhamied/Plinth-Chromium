import AppKit
import SwiftUI
import PlinthAI
import PlinthBarUI
import PlinthModel
import PlinthPanels
import PlinthSidebar

/// Colours for the window surface and the sidebar. Calm greys that let the page and accent lead.
struct ShellPalette {
    let surface: Color
    let raised: Color
    let hover: Color
    let primary: Color
    let secondary: Color
    let tertiary: Color
    let hairline: Color
    let pageShadow: Color

    init(_ scheme: ColorScheme, isPrivate: Bool = false) {
        if isPrivate {
            surface = Color(red: 0.10, green: 0.09, blue: 0.17)
            raised = Color.white.opacity(0.07)
            hover = Color.white.opacity(0.06)
            primary = Color.white.opacity(0.92)
            secondary = Color.white.opacity(0.58)
            tertiary = Color.white.opacity(0.36)
            hairline = Color.white.opacity(0.10)
            pageShadow = Color.black.opacity(0.5)
        } else if scheme == .dark {
            // Warm ink, the brand's dark: a touch of brown in the black, paper-tinted text.
            surface = Color(hex: 0x1C1B19)
            raised = Brand.paper.opacity(0.07)
            hover = Brand.paper.opacity(0.06)
            primary = Brand.paper.opacity(0.94)
            secondary = Brand.paper.opacity(0.58)
            tertiary = Brand.paper.opacity(0.36)
            hairline = Brand.paper.opacity(0.10)
            pageShadow = Color.black.opacity(0.45)
        } else {
            // Warm paper, the brand's light: the icon's tile, a shade deeper so pages sit on it.
            surface = Color(hex: 0xEDE7DB)
            raised = Color(hex: 0xFAF8F3)
            hover = Brand.ink.opacity(0.05)
            primary = Brand.ink.opacity(0.92)
            secondary = Brand.ink.opacity(0.58)
            tertiary = Brand.ink.opacity(0.38)
            hairline = Brand.sand.opacity(0.9)
            pageShadow = Brand.ink.opacity(0.14)
        }
    }
}

/// Everything Plinth draws in a window: the surface with the page hole, the dock or the sidebar,
/// and the panels that float over the page.
struct WindowRoot: View {
    let app: ChromiumApp
    let controller: BrowserWindowController
    let chrome: WindowChrome
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let g = controller.geometryForDrawing(chrome)
            let palette = ShellPalette(scheme, isPrivate: controller.isPrivate)
            let tint = app.spaceTint(in: controller.windowID, scheme)
            // SwiftUI measures from the top; the controller's frames are AppKit's (from the bottom).
            let flip = { (r: CGRect) in CGRect(x: r.minX, y: size.height - r.maxY, width: r.width, height: r.height) }
            let holes = chrome.attached.values.map(flip)
            let pending = chrome.pendingFrames.map(flip)
            let radius = g.cornerRadius

            ZStack(alignment: .topLeading) {
                Surface(holes: holes, radius: radius, palette: palette, tint: tint)
                // Pages shown as a device: their room, the bezel and the device's toolbar (Devices/).
                if !chrome.chromeHidden {
                    ForEach(Array(app.devices.stages[controller.windowID] ?? [:]), id: \.key) { page, stage in
                        if let state = app.devices.state(of: page) {
                            DeviceStage(app: app, page: page, state: state, room: flip(stage.room), screen: flip(stage.screen),
                                        scale: stage.scale, radius: radius, palette: palette)
                        }
                    }
                }
                // A page whose window is still being made shows as a blank sheet, not a hole to the desktop.
                ForEach(Array(pending.enumerated()), id: \.offset) { _, r in
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(scheme == .dark ? Color(white: 0.16) : .white)
                        .frame(width: r.width, height: r.height)
                        .offset(x: r.minX, y: r.minY)
                }
                if let d = chrome.splitDivider {
                    SplitDivider(controller: controller, dragging: chrome.draggingDivider)
                        .frame(width: d.width, height: d.height)
                        .offset(x: flip(d).minX, y: flip(d).minY)
                }
                ForEach(Array(chrome.inspectors), id: \.key) { page, frames in
                    InspectorPanel(controller: controller, page: page, frames: frames, radius: radius, palette: palette, flip: flip)
                }
                if !chrome.chromeHidden {
                    if holes.isEmpty && pending.isEmpty {
                        HomeView(app: app, controller: controller, frame: flip(g.pageFrame(in: size)), radius: radius, palette: palette)
                    }
                    switch g.layout {
                    case .dock:
                        TopStrip(app: app, controller: controller, palette: palette)
                            .frame(width: size.width, height: ContentGeometry.titlebarHeight)
                        if g.accessoryHeight > 0 {
                            DockAccessoryRow(app: app, controller: controller)
                                .frame(width: size.width - BarMetrics.standard.sideInset * 2, height: ContentGeometry.accessoryRowHeight,
                                       alignment: .leading)
                                .offset(x: BarMetrics.standard.sideInset,
                                        y: size.height - BarMetrics.standard.barHeight - BarMetrics.standard.bottomInset
                                            - ContentGeometry.accessoryRowHeight - 2)
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                        DockHost(app: app, controller: controller, chrome: chrome)
                            .frame(width: size.width - BarMetrics.standard.sideInset * 2, height: BarMetrics.standard.barHeight)
                            .offset(x: BarMetrics.standard.sideInset, y: size.height - BarMetrics.standard.barHeight - BarMetrics.standard.bottomInset)
                    case .sidebar:
                        SidebarHost(app: app, controller: controller, chrome: chrome, collapsed: g.sidebarCollapsed)
                            .frame(width: g.sidebarColumnWidth, height: size.height, alignment: .topLeading)
                            .clipped()
                        if let strip = g.addressStripFrame(in: size).map(flip) {
                            AddressStrip(app: app, controller: controller, palette: palette)
                                .frame(width: strip.width, height: strip.height)
                                .offset(x: strip.minX, y: strip.minY)
                        }
                    }
                    // The sidebar shows loading on its Now card; the dock layout shows it along the page's top.
                    if g.layout == .dock {
                        ProgressLine(app: app, controller: controller, frame: holes.first,
                                     accent: app.spaceAccent(in: controller.windowID, scheme))
                    }
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
        }
        .ignoresSafeArea()
        .preferredColorScheme(controller.isPrivate ? .dark : nil)
    }
}

/// The window's surface. The pages' own windows sit on top of it; a hairline frames each page.
struct Surface: View {
    let holes: [CGRect]
    let radius: CGFloat
    let palette: ShellPalette
    var tint = SpaceTint()

    var body: some View {
        // Top-leading, so each hairline's offset is the hole's own position (not added to a centred one).
        ZStack(alignment: .topLeading) {
            Rectangle().fill(palette.surface)
            // The space's colour, washed over the surface.
            if !tint.isEmpty { Rectangle().fill(tint.wash) }
            // A hairline and a soft shadow around each page, so it reads as a sheet lying on the surface.
            ForEach(Array(holes.enumerated()), id: \.offset) { _, hole in
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(palette.hairline, lineWidth: 1)
                    .frame(width: hole.width + 1, height: hole.height + 1)
                    .offset(x: hole.minX - 0.5, y: hole.minY - 0.5)
                    .allowsHitTesting(false)
            }
        }
        .allowsHitTesting(false)
    }
}

/// The strip behind the traffic lights in the dock layout, with the extension buttons on the right.
struct TopStrip: View {
    let app: ChromiumApp
    let controller: BrowserWindowController
    let palette: ShellPalette

    var body: some View {
        HStack {
            Spacer().frame(width: 76)   // traffic lights
            LintelMarkView(size: 18).opacity(0.9).help("Lintel")
            if !controller.isPrivate {
                DockSpaceSwitcher(app: app, window: controller.windowID, palette: palette).padding(.leading, 8)
            }
            Spacer()
            ExtensionStrip(app: app, controller: controller, palette: palette)
                .padding(.trailing, 10)
        }
        .frame(maxHeight: .infinity)
    }
}

/// A thin accent line along the top of the page while it loads.
struct ProgressLine: View {
    let app: ChromiumApp
    let controller: BrowserWindowController
    let frame: CGRect?
    let accent: Color

    var body: some View {
        let id = controller.shown.first
        let _ = app.loadingTick   // redraw as progress changes
        if let frame, let id, let progress = app.pool.progress[id] {
            Capsule().fill(Brand.skyAcross)
                .frame(width: max(8, (frame.width - 24) * progress), height: 2)
                .offset(x: frame.minX + 12, y: frame.minY - 4)
                .animation(.easeOut(duration: 0.2), value: progress)
                .allowsHitTesting(false)
        }
    }
}

/// Group chips, or a suggestion to group sites you keep open together, just above the dock.
struct DockAccessoryRow: View {
    let app: ChromiumApp
    let controller: BrowserWindowController
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let store = app.store!
        let windowID = controller.windowID
        let focused = store.window(windowID)?.focusedGroup
        let groups = store.groups(in: windowID)
        let accent = app.spaceAccent(in: windowID, scheme)
        HStack(spacing: 8) {
            if !groups.isEmpty {
                ForEach(groups) { group in
                    GroupChipView(group: group, isFiltering: focused == group.id, accent: accent,
                                  icon: { app.pool.favicons.image(for: $0) },
                                  onToggle: { focused == group.id ? store.setFocus(nil, in: windowID) : store.showGroup(group.id, in: windowID) },
                                  onRemove: { store.deleteGroup(group.id) })
                }
            } else if let suggestion = app.visibleGroupSuggestion(for: windowID) {
                GroupSuggestionView(suggestion: suggestion, accent: accent, icon: { app.pool.favicons.image(for: $0) },
                                    onGroup: { store.showGroup(store.acceptSuggestion(suggestion), in: windowID) },
                                    onNotNow: { app.notNow(suggestion) },
                                    onNeverSuggest: { app.stopSuggestingGroups(declining: suggestion) })
            }
            Spacer(minLength: 0)
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: groups)
    }
}

/// Plinth's bottom bar, fed from the store, exactly as in the Mac app.
struct DockHost: View {
    let app: ChromiumApp
    let controller: BrowserWindowController
    let chrome: WindowChrome
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let windowID = controller.windowID
        let state = app.store.window(windowID)
        let selected = app.shownSelection(in: windowID)
        let split = state?.split.flatMap { pair in selected.map(pair.contains) == true ? pair : nil }
        let input = BarInput(pins: app.store.pins(in: windowID), sites: app.store.visibleSites(in: windowID),
                             selected: selected, split: split, wasCompact: chrome.barWasCompact)
        let engine = app.layoutEngine
        let _ = app.loadingTick
        let nav = BarNavState(hasPage: selected != nil,
                              canGoBack: selected.map(app.pool.canGoBack) ?? false,
                              canGoForward: selected.map(app.pool.canGoForward) ?? false,
                              isLoading: selected.map(app.pool.isLoading) ?? false)
        BottomBarView(
            layoutForWidth: { width in
                let layout = engine.layout(input, barWidth: width, metrics: .standard, measure: BarTextMeasurer.width)
                chrome.barWasCompact = layout.compact
                chrome.barScrolls = layout.scrolls
                return layout
            },
            accent: app.spaceAccent(in: windowID, scheme),
            icon: { app.pool.favicons.image(for: $0) },
            downloads: app.downloads.list.barState,
            nav: nav,
            spaces: controller.isPrivate ? [] : app.store.spaces.filter { $0.id != state?.spaceID }
                .map { BarSpaceTarget(id: $0.id, name: $0.name) },
            sharedPins: controller.isPrivate || app.store.spaces.count < 2 ? nil
                : Set(app.store.pins(in: windowID).filter(\.isShared).map(\.id)),
            onAction: { app.handle($0, in: windowID) }
        )
        .colorMultiply(controller.isPrivate ? Color(red: 0.78, green: 0.76, blue: 1.0) : .white)
        // How many pages are on the shelf, on the bar's shelf button.
        .overlay(alignment: .topTrailing) {
            let count = app.store.shelf(in: windowID).count
            if count > 0 {
                Text("\(min(count, 99))").font(.system(size: 9, weight: .bold, design: .rounded))
                    .foregroundStyle(.white).padding(.horizontal, 4).frame(minWidth: 15, minHeight: 15)
                    .background(Capsule().fill(app.spaceAccent(in: windowID, scheme)))
                    .offset(x: -Self.shelfBadgeInset(withDownloads: app.downloads.list.barState != nil), y: 8)
                    .transition(.scale.combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: app.store.shelf(in: windowID).count)
    }

    /// Distance from the bar's right edge to the shelf button's top-right corner (the bar's own
    /// arithmetic: padding, then the search button, then the downloads button if shown).
    static func shelfBadgeInset(withDownloads: Bool) -> CGFloat {
        let m = BarMetrics.standard
        let search = m.searchPadding * 2 + BarTextMeasurer.width("Search", style: .regular) + m.searchGap
            + BarTextMeasurer.width("⌘L", style: .regular)
        return m.barPadding + search + 4 + (withDownloads ? 36 : 0) - 4
    }
}

/// The command bar, shelf, history, bookmarks or find strip, floating over the page.
struct PanelLayer: View {
    let app: ChromiumApp
    let controller: BrowserWindowController
    let chrome: WindowChrome
    let size: CGSize
    let geometry: ContentGeometry
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let accent = app.spaceAccent(in: controller.windowID, scheme)
        let page = geometry.pageFrame(in: size)
        // Panels sit over the page, centred on it. With the dock they rise from the bar, where the eye
        // already is; with the sidebar the command bar sits at eye level, a little above the middle.
        let centreX = page.midX
        let lift: CGFloat = geometry.layout == .dock ? ContentGeometry.dockHeight + 12 : max(24, size.height * 0.42)
        switch chrome.panel {
        case .none:
            EmptyView()
        case .command(let text, let newPage):
            ZStack(alignment: .bottom) {
                Dimmer { controller.dismissPanel() }
                CommandBarView(
                    initialText: text, opensNewPage: newPage, accent: accent,
                    results: { query in
                        if query.isEmpty {
                            _ = app.store.suggestions(for: "")
                            return controller.isPrivate ? [] : app.store.suggestedPages(in: controller.windowID)
                        }
                        // Bookmarks are listed under their own heading, as on the Mac.
                        return app.bookmarks.results(for: query, amid: app.store.suggestions(for: query, limit: 7,
                                                                                               in: controller.windowID))
                    },
                    semanticResults: { query in await app.semanticResults(for: query, in: controller.windowID) },
                    searchSuggestions: { query in
                        await app.searchSuggestions(for: query, isPrivate: controller.isPrivate)
                    },
                    // "Switch to tab", "Go to pinned tab" and "Restore tab" for tabs that already exist.
                    tabActions: { app.store.commandHead(for: $0, results: $1, in: controller.windowID) },
                    icon: { app.pool.favicons.image(for: $0) },
                    onSubmit: { controller.submit($0) },
                    onDismiss: { controller.dismissPanel() }
                )
                .offset(x: centreX - size.width / 2)
                .padding(.bottom, lift)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            .transition(.opacity)
        case .shelf:
            ZStack(alignment: .bottom) {
                Dimmer { controller.dismissPanel() }
                ShelfView(
                    entries: app.store.shelf(in: controller.windowID), accent: accent,
                    icon: { app.pool.favicons.image(for: $0) },
                    snapshot: { app.snapshots.snapshot(for: $0) },
                    hasSnapshot: { app.snapshots.hasSnapshot(for: $0) },
                    onRestore: { entry, page in
                        let ids = app.store.restore(entry: entry, page: page, into: controller.windowID)
                        controller.dismissPanel()
                        controller.refreshContent()
                        controller.showResumeCard(forRestored: ids)
                    },
                    onRemove: { entry, page in app.store.removeFromShelf(entry: entry, page: page) },
                    onDismiss: { controller.dismissPanel() },
                    semanticResults: { query in await app.semanticResults(for: query, in: controller.windowID) },
                    onOpenResult: { controller.submit(.result($0)) },
                    onClearAll: { app.clearShelf(in: controller.windowID) },
                    undoCount: app.store.clearedShelfPageCount,
                    onUndoClear: { app.undoClearShelf() }
                )
                .offset(x: centreX - size.width / 2)
                .padding(.bottom, lift)
            }
        case .downloads:
            // Under the downloads button: bottom right in the dock layout, beside the sidebar's foot otherwise.
            ZStack(alignment: geometry.layout == .dock ? .bottomTrailing : .bottomLeading) {
                Dimmer { controller.dismissPanel() }
                let model = app.downloads!
                DownloadsTrayView(items: model.list.items, accent: accent,
                                  onOpen: { model.open($0) }, onReveal: { model.reveal($0) },
                                  onCancel: { model.cancel($0) }, onRemove: { model.remove($0) },
                                  onClear: { model.clear() }, onDismiss: { controller.dismissPanel() })
                    .padding(geometry.layout == .dock ? .trailing : .leading,
                             geometry.layout == .dock ? 120 : geometry.sidebarColumnWidth + 12)
                    .padding(.bottom, geometry.layout == .dock ? lift : 12)
                    .transition(.scale(scale: 0.96, anchor: .bottom).combined(with: .opacity))
            }
        case .history:
            ZStack(alignment: .bottom) {
                Dimmer { controller.dismissPanel() }
                historyPanel(accent: accent)
                    .offset(x: centreX - size.width / 2)
                    .padding(.bottom, lift)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        case .bookmarks:
            ZStack(alignment: .bottom) {
                Dimmer { controller.dismissPanel() }
                bookmarksPanel(accent: accent)
                    .offset(x: centreX - size.width / 2)
                    .padding(.bottom, lift)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        case .bookmark(let id, let isNew):
            ZStack(alignment: .bottom) {
                Dimmer { controller.dismissPanel() }
                bookmarkCard(id: id, isNew: isNew, accent: accent)
                    .offset(x: centreX - size.width / 2)
                    .padding(.bottom, lift)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        case .space(let id):
            ZStack(alignment: .center) {
                Dimmer { controller.dismissPanel() }
                SpaceEditor(app: app, window: controller.windowID, space: id, onClose: { controller.dismissPanel() })
                    .id(id)
                    .offset(x: centreX - size.width / 2)
                    .transition(.scale(scale: 0.96).combined(with: .opacity))
            }
        case .ask:
            ZStack(alignment: .bottom) {
                Dimmer { controller.dismissPanel() }
                AskPanelView(
                    scopes: controller.askScopes(),
                    selectedScope: Binding(get: { chrome.askScope }, set: { chrome.askScope = $0 }),
                    answer: chrome.askAnswer,
                    isStreaming: chrome.askStreaming,
                    message: chrome.askMessage,
                    canTurnOn: app.ai.availability == .turnedOff,
                    accent: accent,
                    initialQuestion: chrome.askQuestion,
                    onAsk: { controller.ask($0) },
                    onStop: { controller.stopAsk() },
                    onTurnOn: {
                        app.ai.setEnabled(true)
                        app.ai.refreshAvailability()
                        chrome.askMessage = BrowserWindowController.askMessage(for: app.ai.availability)
                    },
                    onDismiss: { controller.dismissPanel() }
                )
                .offset(x: centreX - size.width / 2)
                .padding(.bottom, lift)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        case .find:
            ZStack(alignment: .bottom) {
                FindBarView(accent: accent, notFound: Binding(get: { chrome.findNotFound }, set: { chrome.findNotFound = $0 }),
                            onFind: { controller.find($0, backwards: $1) },
                            onDismiss: { controller.dismissPanel() })
                    .offset(x: centreX - size.width / 2)
                    .padding(.bottom, lift)
            }
            .frame(width: size.width, height: size.height)
        }
    }
}

/// What floats above the pages, in the overlay window: the panels, and the sidebar's hover flyout.
struct OverlayRoot: View {
    let app: ChromiumApp
    let controller: BrowserWindowController
    let chrome: WindowChrome
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let g = controller.geometryForDrawing(chrome)
            ZStack(alignment: .topLeading) {
                // Rounds the pages' corners by covering them with the surface colour.
                if !chrome.chromeHidden {
                    let framed = app.devices.stages[controller.windowID] ?? [:]
                    let pages = chrome.attached.filter { framed[$0.key] == nil }.map(\.value)
                    CornerCaps(frames: (pages + chrome.inspectors.values.map(\.panel)).map { r in
                        CGRect(x: r.minX, y: size.height - r.maxY, width: r.width, height: r.height)
                    }, radius: g.cornerRadius, colour: ShellPalette(scheme, isPrivate: controller.isPrivate).surface,
                       tint: app.spaceTint(in: controller.windowID, scheme))
                    // A page shown as a device is rounded like the device's screen, inside its bezel.
                    ForEach(Array(framed), id: \.key) { page, stage in
                        if let r = chrome.attached[page], let state = app.devices.state(of: page) {
                            DeviceScreenCorners(state: state, room: Self.place(stage.room, like: stage.screen, at: r, height: size.height),
                                                screen: Self.place(stage.screen, like: stage.screen, at: r, height: size.height),
                                                scale: stage.scale, radius: g.cornerRadius,
                                                palette: ShellPalette(scheme, isPrivate: controller.isPrivate))
                        }
                    }
                }
                // The peek card's page, rounded against the card's body (Peek/PeekController.swift).
                if let r = chrome.peekPage {
                    CornerCaps(frames: [CGRect(x: r.minX, y: size.height - r.maxY, width: r.width, height: r.height)],
                               radius: PeekLayout.pageRadius, colour: PanelPalette(scheme).inputFill)
                }
                // And a popup card's page (Popups/).
                if let r = chrome.popupPage {
                    CornerCaps(frames: [CGRect(x: r.minX, y: size.height - r.maxY, width: r.width, height: r.height)],
                               radius: PopupLayout.pageRadius,
                               colour: PanelPalette(controller.isPrivate ? .dark : scheme).inputFill)
                }
                if chrome.flyoutOpen {
                    // A click on the page side closes the flyout.
                    Color.black.opacity(0.06)
                        .contentShape(Rectangle())
                        .onTapGesture { controller.closeFlyout(after: 0) }
                        .transition(.opacity)
                    SidebarHost(app: app, controller: controller, chrome: chrome, collapsed: false, inFlyout: true)
                        .frame(width: ContentGeometry.sidebarWidth, height: size.height)
                        .background {
                            let shape = UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 0,
                                                               bottomTrailingRadius: 14, topTrailingRadius: 14, style: .continuous)
                            ZStack {
                                shape.fill(ShellPalette(scheme, isPrivate: controller.isPrivate).surface)
                                    .shadow(color: .black.opacity(0.28), radius: 18, x: 6)
                                shape.fill(app.spaceTint(in: controller.windowID, scheme).wash)
                                    .opacity(app.spaceTint(in: controller.windowID, scheme).isEmpty ? 0 : 1)
                            }
                        }
                        .onHover { inside in if inside { controller.openFlyout() } else { controller.closeFlyout() } }
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
                PanelLayer(app: app, controller: controller, chrome: chrome, size: size, geometry: g)
                // "Put away" notice, near the shelf it points to.
                if let notice = chrome.notice {
                    HStack(spacing: 8) {
                        LintelMarkView(size: 18)
                        Text(notice).font(Brand.display(13, weight: .medium)).lineLimit(1)
                    }
                    .padding(.horizontal, 14).frame(height: 34)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
                    .shadow(color: .black.opacity(0.2), radius: 10, y: 4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity,
                           alignment: g.layout == .dock ? .bottomTrailing : .bottomLeading)
                    .padding(g.layout == .dock ? .trailing : .leading, g.layout == .dock ? 60 : g.sidebarColumnWidth + 12)
                    .padding(.bottom, g.layout == .dock ? ContentGeometry.dockHeight + 10 : 14)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .allowsHitTesting(false)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
        }
        .ignoresSafeArea()
        .preferredColorScheme(controller.isPrivate ? .dark : nil)
    }

    /// A device stage's rect (laid out in the window's content, from the bottom) in the overlay, from the top.
    /// The overlay sits elsewhere, so it moves by however far apart the stage's screen and the page's window are.
    static func place(_ rect: CGRect, like screen: CGRect, at page: CGRect, height: CGFloat) -> CGRect {
        let moved = rect.offsetBy(dx: page.minX - screen.minX, dy: page.minY - screen.minY)
        return CGRect(x: moved.minX, y: height - moved.maxY, width: moved.width, height: moved.height)
    }
}

/// The four corners outside each page's rounded rectangle, filled with the surface colour.
struct CornerCaps: View {
    let frames: [CGRect]
    let radius: CGFloat
    let colour: Color
    /// The space's wash, drawn across the whole window as `Surface` draws it.
    var tint = SpaceTint()

    var body: some View {
        Canvas { ctx, size in
            // The overlay starts below the title strip; the wash starts at the window's top.
            let top = CGPoint(x: 0, y: -ContentGeometry.overlayTopInset), bottom = CGPoint(x: size.width, y: size.height)
            for f in frames where radius > 0 {
                let rounded = Path(roundedRect: f, cornerRadius: radius, style: .continuous)
                for corner in [CGPoint(x: f.minX, y: f.minY), CGPoint(x: f.maxX - radius, y: f.minY),
                               CGPoint(x: f.minX, y: f.maxY - radius), CGPoint(x: f.maxX - radius, y: f.maxY - radius)] {
                    let square = Path(CGRect(origin: corner, size: CGSize(width: radius, height: radius)))
                    ctx.fill(square.subtracting(rounded), with: .color(colour))
                    if !tint.isEmpty {
                        ctx.fill(square.subtracting(rounded), with: .linearGradient(tint.gradient, startPoint: top, endPoint: bottom))
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// A light wash over the page while a panel is open. Clicking it closes the panel. It is not fully
/// clear on purpose: the window server sends clicks on fully transparent pixels to the page below.
struct Dimmer: View {
    let onTap: () -> Void
    var body: some View {
        Color.black.opacity(0.12)
            .contentShape(Rectangle())
            .onTapGesture(perform: onTap)
    }
}

/// The gap between split pages. Drag it to share the width differently; double-click to even it out.
struct SplitDivider: View {
    let controller: BrowserWindowController
    let dragging: Bool
    @State private var hovering = false

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.clear.contentShape(Rectangle())
                Capsule()
                    .fill(dragging ? Brand.blue : Color.primary.opacity(hovering ? 0.45 : 0.18))
                    .frame(width: dragging || hovering ? 4 : 3, height: min(56, geo.size.height / 4))
                    .animation(.easeOut(duration: 0.15), value: hovering)
                    .animation(.easeOut(duration: 0.15), value: dragging)
            }
            .onHover { inside in
                hovering = inside
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in controller.dragSplitDivider(to: value.location.x) }
                    .onEnded { _ in controller.endSplitDividerDrag() }
            )
            .onTapGesture(count: 2) { controller.resetSplitDivider() }
        }
    }
}

/// The address above the page, when Settings puts it there instead of in the sidebar, laid out as Arc lays
/// out its own: back, forward and reload on the left (they leave the sidebar with it), and the address in
/// the middle as plain text. Clicking it opens the command bar to edit (as ⌘L does); the link before it
/// copies the page's full address.
struct AddressStrip: View {
    let app: ChromiumApp
    let controller: BrowserWindowController
    let palette: ShellPalette
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let windowID = controller.windowID
        let selected = app.shownSelection(in: windowID)
        let page = selected.flatMap { app.store.page($0) }
        let favicons = app.pool.favicons
        let _ = favicons.images.count   // redraw when an icon arrives
        let _ = app.loadingTick
        let key = page.map { app.identity.key(for: $0.url) }
        let isLoading = selected.map(app.pool.isLoading) ?? false
        ZStack {
            HStack(spacing: 2) {
                StripButton(symbol: "chevron.left", help: "Back (⌘[)", palette: palette,
                            enabled: selected.map(app.pool.canGoBack) ?? false) { app.handle(.goBack, in: windowID) }
                StripButton(symbol: "chevron.right", help: "Forward (⌘])", palette: palette,
                            enabled: selected.map(app.pool.canGoForward) ?? false) { app.handle(.goForward, in: windowID) }
                StripButton(symbol: isLoading ? "xmark" : "arrow.clockwise", help: isLoading ? "Stop" : "Reload (⌘R)",
                            palette: palette, enabled: selected != nil) {
                    app.handle(isLoading ? .stopLoading : .reload, in: windowID)
                }
                Spacer(minLength: 0)
            }
            StripAddress(current: page.map { SidebarView.Current(name: $0.name, url: $0.url, key: app.identity.key(for: $0.url)) },
                         accent: app.spaceAccent(in: windowID, scheme),
                         icon: key.flatMap { favicons.image(for: $0) }, palette: palette,
                         progress: selected.flatMap { app.pool.progress[$0] },
                         onCopy: { app.copyAddress(in: windowID) }) {
                app.handle(.openCommandBar, in: windowID)
            }
            // Centred on the strip, and clear of the buttons on either side.
            .padding(.horizontal, AddressStrip.sideRoom)
        }
    }

    /// Room kept on each side of the address: the three buttons and a gap.
    static let sideRoom: CGFloat = 112
}

/// The address in the middle of the strip: a link that copies it, the site's icon, and its host as plain
/// text (its path too while hovered). Loading runs under it in the brand's sky.
struct StripAddress: View {
    let current: SidebarView.Current?
    /// The space's accent, for the sign that the link was copied.
    let accent: Color
    let icon: NSImage?
    let palette: ShellPalette
    let progress: Double?
    let onCopy: () -> Bool
    let onOpen: () -> Void
    @State private var hovered = false
    @State private var linkHovered = false
    @State private var copied = false
    @State private var copiedAt = Date.distantPast

    var body: some View {
        HStack(spacing: 2) {
            if current != nil {
                Button(action: copy) {
                    Image(systemName: copied ? "checkmark" : "link")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(copied ? accent : linkHovered ? palette.primary : palette.secondary)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(linkHovered ? palette.hover : .clear))
                        .contentShape(Circle())
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(PressStyle(scale: 0.86))
                .onHover { linkHovered = $0 }
                .help(copied ? "Copied" : "Copy link")
                // "Copied" shows beside the link without moving the centred address.
                .overlay(alignment: .trailing) {
                    if copied {
                        Text("Copied")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(accent)
                            .fixedSize()
                            .offset(x: -30)
                            .transition(.opacity.combined(with: .offset(x: 6)))
                    }
                }
            }
            Button(action: onOpen) {
                HStack(spacing: 7) {
                    if let current {
                        SiteIconView(key: current.key, name: current.url.host ?? "", image: icon, size: 14)
                        let (host, path) = SidebarView.addressParts(current.url)
                        (Text(host).foregroundStyle(palette.primary)
                            + Text(hovered ? path : "").foregroundStyle(palette.tertiary))
                            .font(.system(size: 13, weight: .medium))
                            .lineLimit(1).truncationMode(.middle)
                    } else {
                        Image(systemName: "magnifyingglass").font(.system(size: 11.5, weight: .semibold))
                        Text("Search or enter address").font(.system(size: 13))
                    }
                }
                .foregroundStyle(palette.tertiary)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(Capsule().fill(hovered ? palette.hover : .clear))
                .contentShape(Capsule())
            }
            .buttonStyle(PressStyle(scale: 0.985))
            .onHover { hovered = $0 }
            .help(current.map { "\($0.url.absoluteString)\nClick to change (⌘L)" } ?? "Search or enter address (⌘L)")
        }
        .overlay(alignment: .bottom) {
            if let progress {
                GeometryReader { g in
                    Capsule().fill(Brand.skyAcross)
                        .frame(width: max(10, (g.size.width - 16) * progress), height: 2)
                        .offset(x: 8, y: g.size.height + 2)
                        .animation(.easeOut(duration: 0.2), value: progress)
                }
                .transition(.opacity)
                .allowsHitTesting(false)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: current)
        .animation(.easeOut(duration: 0.12), value: hovered)
        .animation(.easeOut(duration: 0.18), value: copied)
    }

    private func copy() {
        guard onCopy() else { return }
        copied = true
        let at = Date()
        copiedAt = at
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.4))
            if copiedAt == at { copied = false }
        }
    }
}

extension ChromiumApp {
    /// Puts the full address of the page the window shows on the pasteboard, as a link and as text.
    /// False on Home, where there is none.
    @discardableResult
    func copyAddress(in window: WindowID) -> Bool {
        guard let url = shownSelection(in: window).flatMap({ store.page($0)?.url }) else { return false }
        let pasteboard = Self.addressPasteboard
        pasteboard.clearContents()
        pasteboard.writeObjects([url as NSURL])
        pasteboard.setString(url.absoluteString, forType: .string)
        return true
    }

    /// The general pasteboard. PLINTH_PASTEBOARD names another, so scripted runs leave the real one alone.
    static var addressPasteboard: NSPasteboard {
        ProcessInfo.processInfo.environment["PLINTH_PASTEBOARD"].map { NSPasteboard(name: NSPasteboard.Name($0)) } ?? .general
    }
}

/// A round icon button beside the address above the page, drawn like the sidebar's.
struct StripButton: View {
    let symbol: String
    let help: String
    let palette: ShellPalette
    var enabled = true
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(enabled ? (hovered ? palette.primary : palette.secondary) : palette.tertiary.opacity(0.6))
                .frame(width: 30, height: 30)
                .background(Circle().fill(hovered && enabled ? palette.hover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.86))
        .disabled(!enabled)
        .help(help)
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: 0.12), value: hovered)
    }
}
