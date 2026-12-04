import AppKit
import SwiftUI
import UniformTypeIdentifiers
import PlinthBarUI
import PlinthModel
import PlinthPanels
import PlinthSidebar

/// Feeds the sidebar from the store, the same way `DockHost` feeds the bar.
struct SidebarHost: View {
    let app: ChromiumApp
    let controller: BrowserWindowController
    let chrome: WindowChrome
    let collapsed: Bool
    /// Drawn in the overlay over the page, opened by hovering the rail.
    var inFlyout = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let windowID = controller.windowID
        let state = app.store.window(windowID)
        let selected = app.shownSelection(in: windowID)
        let split = state?.split.flatMap { pair in selected.map(pair.contains) == true ? pair : nil }
        let input = BarInput(pins: app.store.pins(in: windowID), sites: app.store.visibleSites(in: windowID),
                             selected: selected, split: split)
        let _ = app.loadingTick
        let favicons = app.pool.favicons
        let _ = favicons.images.count   // redraw when an icon arrives
        let _ = (app.soundingPages, app.mutedPages, app.prefs.value.mutedSites)   // redraw the speakers
        let page = selected.flatMap { app.store.page($0) }
        let nav = BarNavState(hasPage: selected != nil,
                              canGoBack: selected.map(app.pool.canGoBack) ?? false,
                              canGoForward: selected.map(app.pool.canGoForward) ?? false,
                              isLoading: selected.map(app.pool.isLoading) ?? false)
        let palette = ShellPalette(scheme, isPrivate: controller.isPrivate)
        let accent = app.spaceAccent(in: windowID, scheme)
        let space = app.store.activeSpace(in: windowID)
        let spaces = app.store.spaces
        let downloads = app.downloads.list
        let finished = app.downloads.justFinished.flatMap { id in downloads.items.first { $0.id == id }?.filename }
        SidebarView(
            model: SidebarModel(input),
            collapsed: collapsed,
            palette: palette,
            accent: accent,
            current: page.map { SidebarView.Current(name: $0.name, url: $0.url, key: app.identity.key(for: $0.url)) },
            nav: nav,
            progress: selected.flatMap { app.pool.progress[$0] },
            groups: app.store.groups(in: windowID),
            suggestion: app.visibleGroupSuggestion(for: windowID).map { suggestion in
                AnyView(SidebarGroupSuggestion(suggestion: suggestion, palette: palette, accent: accent,
                                               icon: { favicons.image(for: $0) },
                                               onGroup: { app.store.showGroup(app.store.acceptSuggestion(suggestion), in: windowID) },
                                               onNotNow: { app.notNow(suggestion) },
                                               onNeverSuggest: { app.stopSuggestingGroups(declining: suggestion) }))
            },
            focusedGroup: state?.focusedGroup,
            shelfCount: app.store.shelf(in: windowID).count,
            downloads: SidebarView.Downloads(running: downloads.running, bar: downloads.barState, justFinished: finished),
            listFolders: app.prefs.value.listFolders,
            leavesRoomForTrafficLights: !inFlyout,
            clock: Date(),
            icon: { favicons.image(for: $0) },
            tint: { favicons.tint(for: $0) },
            onAction: { app.handle($0, in: windowID) },
            onToggleCollapsed: {
                if inFlyout { controller.closeFlyout(after: 0) }
                app.prefs.update { $0.sidebarCollapsed.toggle() }
            },
            onFocusGroup: { app.store.setFocus($0, in: windowID) },
            onFolderStyle: { id, asList in
                app.prefs.update { if asList { $0.listFolders.insert(id) } else { $0.listFolders.remove(id) } }
            },
            onSettings: { app.showSettings() },
            onBookmarks: { controller.toggleBookmarks() },
            onHistory: { controller.toggleHistory() },
            extensions: AnyView(ExtensionsButton(app: app, controller: controller, palette: palette)),
            // Which space's pages these are: a change slides the column across.
            spaceID: space?.id,
            spaceDirection: chrome.spaceDirection,
            // The name shows once there is more than one space to tell apart.
            spaceHeader: space.flatMap { spaces.count > 1 ? AnyView(SidebarSpaceHeader(app: app, window: windowID, space: $0, palette: palette)) : nil },
            spaceBar: space == nil ? nil : AnyView(SidebarSpaceBar(app: app, window: windowID, palette: palette)),
            railSpace: space.map { current in
                AnyView(Menu {
                    ForEach(spaces) { other in Button(other.name) { app.switchSpace(other.id, in: windowID) } }
                    Divider()
                    SpaceMenuItems(app: app, window: windowID, space: current)
                } label: {
                    SpaceIcon(space: current, size: 13).foregroundStyle(accent)
                        .frame(width: 30, height: 30)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(accent.opacity(0.16)))
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).help(current.name))
            },
            otherSpaces: spaces.filter { $0.id != space?.id }.map { BarSpaceTarget(id: $0.id, name: $0.name) },
            sharedPins: spaces.count < 2 ? nil : Set(app.store.pins(in: windowID).filter(\.isShared).map(\.id)),
            pinnedExtensions: AnyView(PinnedExtensions(app: app, controller: controller, palette: palette, rail: collapsed)),
            // With the address above the page (Settings → Startup & Pages), the sidebar leaves it out,
            // with back, forward and reload.
            showsAddress: !app.prefs.value.addressOnTop,
            onClosePin: { app.closePinTab($0) },
            sound: { app.sound(of: $0) },
            siteMuted: { app.isSiteMuted($0) },
            onToggleMute: { app.toggleMute($0) },
            onMuteSite: { app.setSiteMuted($0, $1) }
        )
        // The rail opens the full sidebar over the page while the pointer rests on it.
        .onHover { inside in
            guard collapsed, !inFlyout else { return }
            if inside { controller.openFlyout() }
        }
    }
}

/// Plinth's vertical sidebar.
///
/// The same ideas as the bar, stood upright and given room. The address sits at eye level at the top;
/// pins stand on a plinth, as icons or as titled folders; every website wears its own colour (from its
/// icon), so sites are easy to tell apart; pages you haven't touched in a while drift towards faint
/// before Plinth puts them away; and the whole column folds to a rail that opens again on hover.
struct SidebarView: View {
    struct Current: Equatable {
        var name: String
        var url: URL
        var key: SiteKey
    }

    struct Downloads: Equatable {
        var running: [DownloadItem]
        var bar: BarDownloadsState?
        var justFinished: String?
    }

    let model: SidebarModel
    let collapsed: Bool
    let palette: ShellPalette
    let accent: Color
    let current: Current?
    let nav: BarNavState
    let progress: Double?
    let groups: [SiteGroup]
    /// "Group these three?", when the store suggests it.
    var suggestion: AnyView? = nil
    let focusedGroup: GroupID?
    let shelfCount: Int
    let downloads: Downloads
    let listFolders: Set<UUID>
    /// False in the flyout, which already starts below the traffic lights.
    var leavesRoomForTrafficLights = true
    let clock: Date
    let icon: (SiteKey) -> NSImage?
    let tint: (SiteKey) -> Color
    let onAction: (BarAction) -> Void
    let onToggleCollapsed: () -> Void
    let onFocusGroup: (GroupID?) -> Void
    let onFolderStyle: (UUID, _ asList: Bool) -> Void
    let onSettings: () -> Void
    let onBookmarks: () -> Void
    let onHistory: () -> Void
    let extensions: AnyView
    var spaceID: SpaceID? = nil
    var spaceDirection = 1
    var spaceHeader: AnyView? = nil
    var spaceBar: AnyView? = nil
    var railSpace: AnyView? = nil
    var otherSpaces: [BarSpaceTarget] = []
    /// The pins shown in every space; nil when there is only one space.
    var sharedPins: Set<SiteID>? = nil
    /// The pinned extension buttons (in the rail, with the puzzle piece under them).
    var pinnedExtensions: AnyView? = nil
    /// The address field at the top, and back, forward and reload in the header; off when they sit above
    /// the page instead (`AddressStrip`).
    var showsAddress = true
    /// A pin's "Close Tab": unloads its page, which opens at the pin's home page next time.
    var onClosePin: ((SiteID) -> Void)? = nil
    /// A page's sound, shown as a speaker that mutes or unmutes it (PageSound.swift).
    var sound: (PageID) -> PageSound? = { _ in nil }
    var siteMuted: (SiteKey) -> Bool = { _ in false }
    var onToggleMute: ((PageID) -> Void)? = nil
    var onMuteSite: ((SiteKey, Bool) -> Void)? = nil

    @State private var openFolder: UUID?
    @State private var closedListFolders: Set<UUID> = []
    @State private var hovered: String?
    @State private var dropTarget: SiteID?
    @State private var splitTarget: PageID?
    @State private var pinDropTarget: SiteID?
    @Namespace private var selection

    /// Room for the traffic lights at the top left.
    static let trafficLightsWidth: CGFloat = 76
    static let spring = Animation.spring(response: 0.3, dampingFraction: 0.86)

    var body: some View {
        Group {
            if collapsed { rail } else { full }
        }
        .animation(Self.spring, value: model)
        .animation(.easeOut(duration: 0.12), value: hovered)
    }

    // MARK: Full sidebar

    private var full: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if showsAddress { addressField.padding(.horizontal, 10).padding(.top, 4) }
            pinnedExtensions
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    if let spaceHeader { spaceHeader.padding(.horizontal, 10).padding(.top, 10) }
                    if !model.pins.isEmpty { pinned.padding(.horizontal, 10).padding(.top, spaceHeader == nil ? 14 : 8) }
                    if !groups.isEmpty { groupChips.padding(.top, 14) }
                    if let suggestion {
                        suggestion.padding(.horizontal, 10).padding(.top, 12)
                            .transition(.move(edge: .leading).combined(with: .opacity))
                    }
                    newPageRow
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(model.sites.enumerated()), id: \.element.id) { index, site in
                            siteCard(site, index: index)
                                .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity),
                                                        removal: .opacity.combined(with: .scale(scale: 0.96, anchor: .top))))
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
                }
            }
            .scrollIndicators(.never)
            .id(spaceID)
            .transition(.asymmetric(insertion: .move(edge: spaceDirection > 0 ? .trailing : .leading),
                                    removal: .move(edge: spaceDirection > 0 ? .leading : .trailing))
                .combined(with: .opacity))
            .clipped()
            downloadsArea
            if let spaceBar { spaceBar.overlay(alignment: .top) { Rectangle().fill(palette.hairline).frame(height: 1).padding(.horizontal, 12) } }
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // Nothing inside (a long title, a wide card) may widen the sidebar and push it under the traffic lights.
        .clipped()
    }

    private var header: some View {
        HStack(spacing: 0) {
            if leavesRoomForTrafficLights { Spacer().frame(width: Self.trafficLightsWidth) }
            LintelMarkView(size: 20).opacity(0.9).help("Lintel")
            Spacer()
            if showsAddress {
                iconButton("chevron.left", help: "Back (⌘[)", enabled: nav.canGoBack) { onAction(.goBack) }
                iconButton("chevron.right", help: "Forward (⌘])", enabled: nav.canGoForward) { onAction(.goForward) }
                iconButton(nav.isLoading ? "xmark" : "arrow.clockwise", help: nav.isLoading ? "Stop" : "Reload (⌘R)",
                           enabled: nav.hasPage) { onAction(nav.isLoading ? .stopLoading : .reload) }
            }
            iconButton("sidebar.left", help: "Collapse sidebar (⌃⌘S)", action: onToggleCollapsed)
        }
        .padding(.trailing, 6)
        .frame(height: 38)
    }

    /// The "Open" heading doubles as the new-page button: the whole row responds.
    private var newPageRow: some View {
        let isHovered = hovered == "newpage"
        return Button { onAction(.newPage) } label: {
            HStack(spacing: 8) {
                Text("Open").font(Brand.display(11, weight: .bold)).tracking(0.8).textCase(.uppercase)
                    .foregroundStyle(palette.tertiary)
                Spacer()
                if isHovered {
                    Text("New page  ⌘T").font(.system(size: 11, weight: .medium)).foregroundStyle(palette.secondary)
                        .transition(.opacity.combined(with: .move(edge: .trailing)))
                }
                Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isHovered ? palette.primary : palette.secondary)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(isHovered ? accent.opacity(0.25) : palette.hover))
                    .rotationEffect(.degrees(isHovered ? 90 : 0))
            }
            .padding(.leading, 10).padding(.trailing, 6).frame(height: 34)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(isHovered ? palette.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.98))
        .onHover { hovered = $0 ? "newpage" : (hovered == "newpage" ? nil : hovered) }
        .help("New page (⌘T)")
        .padding(.horizontal, 8).padding(.top, 12).padding(.bottom, 2)
    }

    private func sectionTitle<Trailing: View>(_ title: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack {
            Text(title).font(Brand.display(11, weight: .bold)).tracking(0.8).textCase(.uppercase)
                .foregroundStyle(palette.tertiary)
            Spacer()
            trailing()
        }
        .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 4)
    }

    // MARK: Address

    /// The address at eye level (see `AddressField`). Clicking it edits.
    private var addressField: some View {
        AddressField(current: current, colour: current.map { tint($0.key) } ?? accent,
                     icon: current.flatMap { icon($0.key) }, palette: palette, progress: progress) { onAction(.openCommandBar) }
    }

    /// "apple.com" and "/macos/" for an address; www. is dropped.
    static func addressParts(_ url: URL) -> (String, String) {
        var host = url.host ?? url.absoluteString
        if host.hasPrefix("www.") { host.removeFirst(4) }
        let path = url.path == "/" ? "" : url.path
        return (host, path)
    }

    // MARK: Pinned

    private var pinned: some View {
        let iconSlots = model.pins.filter { slot in
            if case .folder(let f) = slot { return !listFolders.contains(f.id) } else { return true }
        }
        let listed = model.pins.compactMap { slot -> SidebarModel.Folder? in
            if case .folder(let f) = slot, listFolders.contains(f.id) { return f } else { return nil }
        }
        return VStack(alignment: .leading, spacing: 0) {
            if !iconSlots.isEmpty {
                VStack(spacing: 0) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 42, maximum: 56), spacing: 8)], spacing: 8) {
                        ForEach(iconSlots) { slot in
                            switch slot {
                            case .pin(let pin): pinTile(pin)
                            case .folder(let folder): folderTile(folder)
                            }
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 7)
                    // The plinth itself, drawn like the slab in the Plinth mark: a solid bar the pins stand on.
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(palette.primary.opacity(0.82))
                        .frame(height: 6)
                        .padding(.horizontal, -2)
                }
                if let id = openFolder, let folder = iconSlots.compactMap({ slot -> SidebarModel.Folder? in
                    if case .folder(let f) = slot, f.id == id { return f } else { return nil }
                }).first {
                    folderTray(folder).padding(.top, 8)
                }
            }
            ForEach(listed) { folder in listFolder(folder).padding(.top, 8) }
        }
        .animation(Self.spring, value: openFolder)
        .animation(Self.spring, value: closedListFolders)
    }

    private func pinTile(_ pin: SidebarModel.Pin) -> some View {
        let colour = tint(pin.key)
        let key = "pin\(pin.id.raw)"
        let isHovered = hovered == key
        // A plain view rather than a Button: on macOS a button keeps the mouse, so it could never be dragged.
        return SiteIconView(key: pin.key, name: pin.name, image: icon(pin.key), size: 20)
            .frame(maxWidth: .infinity, minHeight: 42)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(colour.opacity(pin.isCurrent ? 0.32 : (isHovered ? 0.24 : 0.14))))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(pin.isCurrent ? colour.opacity(0.85) : (pinDropTarget == pin.id ? accent : .clear),
                              lineWidth: pinDropTarget == pin.id ? 2 : 1.5))
            .shadow(color: .black.opacity(pin.isCurrent || isHovered ? 0.18 : 0), radius: 4, y: 2)
            .offset(y: isHovered ? -1.5 : 0)
            .scaleEffect(pinDropTarget == pin.id ? 1.06 : 1)
            .contentShape(Rectangle())
            .onTapGesture { onAction(.selectPin(pin.id)) }
        .help(pin.name + (pin.shortcut.map { "  ⌘\($0)" } ?? ""))
        .onHover { hovered = $0 ? key : (hovered == key ? nil : hovered) }
        .draggable(PinDragItem(id: pin.id.raw.uuidString))
        // Drop another pin on this one to make a folder of the two.
        .dropDestination(for: PinDragItem.self) { items, _ in
            pinDropTarget = nil
            guard let dragged = items.first.flatMap({ UUID(uuidString: $0.id) }).map({ SiteID($0) }),
                  dragged != pin.id else { return false }
            onAction(.groupPins(dragged, onto: pin.id))
            return true
        } isTargeted: { pinDropTarget = $0 ? pin.id : (pinDropTarget == pin.id ? nil : pinDropTarget) }
        .contextMenu { pinMenu(pin) }
    }

    @ViewBuilder
    private func pinMenu(_ pin: SidebarModel.Pin) -> some View {
        if let onClosePin { Button("Close Tab") { onClosePin(pin.id) } }
        Button("Go Back to Home Page") { onAction(.resetPin(pin.id)) }
        Divider()
        let folders = model.pins.compactMap { slot -> SidebarModel.Folder? in
            if case .folder(let f) = slot { return f } else { return nil }
        }
        Menu("Move to Folder") {
            Button("New Folder") { onAction(.movePinToFolder(pin.id, folder: nil)) }
            ForEach(folders.filter { $0.id != pin.folderID }) { f in
                Button(f.name) { onAction(.movePinToFolder(pin.id, folder: f.id)) }
            }
        }
        if pin.folderID != nil { Button("Remove from Folder") { onAction(.removePinFromFolder(pin.id)) } }
        Divider()
        moveToSpace { .movePinToSpace(pin.id, $0) }
        if let sharedPins {
            Toggle("Show in All Spaces", isOn: Binding(get: { sharedPins.contains(pin.id) },
                                                       set: { onAction(.setPinShared(pin.id, $0)) }))
        }
        Button("Unpin") { onAction(.unpin(pin.id)) }
    }

    @ViewBuilder
    private func folderMenu(_ folder: SidebarModel.Folder) -> some View {
        Button("Rename…") { renameFolder(folder) }
        if listFolders.contains(folder.id) {
            Button("Show as Icon") { onFolderStyle(folder.id, false) }
        } else {
            Button("Show as List") { onFolderStyle(folder.id, true) }
        }
        Divider()
        Button("Ungroup") { onAction(.ungroupPinFolder(folder.id)) }
    }

    private func folderDrop(_ folder: SidebarModel.Folder, _ items: [PinDragItem]) -> Bool {
        guard let dragged = items.first.flatMap({ UUID(uuidString: $0.id) }).map({ SiteID($0) }) else { return false }
        onAction(.movePinToFolder(dragged, folder: folder.id))
        return true
    }

    /// A folder as one icon tile: up to four member icons in a 2×2 grid, like a folder of apps.
    private func folderTile(_ folder: SidebarModel.Folder) -> some View {
        let key = "folder\(folder.id)"
        return Button { openFolder = openFolder == folder.id ? nil : folder.id } label: {
            LazyVGrid(columns: [GridItem(.fixed(12), spacing: 3), GridItem(.fixed(12), spacing: 3)], spacing: 3) {
                ForEach(Array(folder.members.prefix(4))) { m in SiteIconView(key: m.key, name: m.name, image: icon(m.key), size: 12) }
            }
            .frame(maxWidth: .infinity, minHeight: 42)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(folder.isCurrent ? accent.opacity(0.22) : (hovered == key ? palette.hover.opacity(2) : palette.hover)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(openFolder == folder.id ? palette.secondary.opacity(0.5) : (folder.isCurrent ? accent.opacity(0.7) : .clear),
                              lineWidth: 1.5))
            .offset(y: hovered == key ? -1.5 : 0)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.92))
        .help(folder.name)
        .onHover { hovered = $0 ? key : (hovered == key ? nil : hovered) }
        .dropDestination(for: PinDragItem.self) { items, _ in folderDrop(folder, items) }
        .contextMenu { folderMenu(folder) }
    }

    /// An icon folder's pins, in a tray under the plinth.
    private func folderTray(_ folder: SidebarModel.Folder) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(folder.name).font(.system(size: 11, weight: .semibold)).foregroundStyle(palette.secondary)
                .padding(.leading, 6).padding(.bottom, 2)
            ForEach(folder.members) { pin in pinRow(pin) }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(palette.hover))
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    /// A folder as a titled list: its name, then its pins by name. Folds with its chevron.
    private func listFolder(_ folder: SidebarModel.Folder) -> some View {
        let isOpen = !closedListFolders.contains(folder.id) || folder.isCurrent
        let key = "listfolder\(folder.id)"
        return VStack(alignment: .leading, spacing: 1) {
            Button {
                if closedListFolders.contains(folder.id) { closedListFolders.remove(folder.id) } else { closedListFolders.insert(folder.id) }
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: isOpen ? "folder.fill" : "folder")
                        .font(.system(size: 13)).foregroundStyle(palette.secondary)
                        .frame(width: 26, height: 26)
                    Text(folder.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(palette.secondary).lineLimit(1)
                    Spacer()
                    Text("\(folder.members.count)").font(.system(size: 10.5, weight: .medium, design: .rounded))
                        .foregroundStyle(palette.tertiary)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(palette.tertiary)
                        .rotationEffect(.degrees(isOpen ? 0 : -90))
                }
                .padding(.leading, 4).padding(.trailing, 8).frame(height: 32)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(hovered == key ? palette.hover : .clear))
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle(scale: 0.98))
            .onHover { hovered = $0 ? key : (hovered == key ? nil : hovered) }
            .dropDestination(for: PinDragItem.self) { items, _ in folderDrop(folder, items) }
            .contextMenu { folderMenu(folder) }
            if isOpen {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(folder.members) { pin in pinRow(pin) }
                }
                .padding(.leading, 14)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    /// A pin by name, inside a folder.
    private func pinRow(_ pin: SidebarModel.Pin) -> some View {
        let colour = tint(pin.key)
        let key = "pinrow\(pin.id.raw)"
        return Button { onAction(.selectPin(pin.id)) } label: {
            HStack(spacing: 9) {
                SiteIconView(key: pin.key, name: pin.name, image: icon(pin.key), size: 13)
                    .frame(width: 22, height: 22)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(colour.opacity(0.18)))
                Text(pin.name).font(.system(size: 13, weight: pin.isCurrent ? .semibold : .regular))
                    .foregroundStyle(palette.primary).lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 6).frame(height: 30)
            .background {
                if pin.isCurrent {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(colour.opacity(0.2))
                        .matchedGeometryEffect(id: "current", in: selection)
                } else if hovered == key {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.hover)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.98))
        .onHover { hovered = $0 ? key : (hovered == key ? nil : hovered) }
        .draggable(PinDragItem(id: pin.id.raw.uuidString))
        .contextMenu { pinMenu(pin) }
    }

    private func renameFolder(_ folder: SidebarModel.Folder) {
        let alert = NSAlert()
        alert.messageText = "Rename Folder"
        let field = NSTextField(string: folder.name)
        field.frame = NSRect(x: 0, y: 0, width: 220, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        if alert.runModal() == .alertFirstButtonReturn {
            let name = field.stringValue.trimmingCharacters(in: .whitespaces)
            if !name.isEmpty { onAction(.renamePinFolder(folder.id, name)) }
        }
    }

    // MARK: Groups

    private var groupChips: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                chip("All", keys: [], isOn: focusedGroup == nil) { onFocusGroup(nil) }
                ForEach(groups) { group in
                    chip(group.name, keys: group.keys, isOn: focusedGroup == group.id) {
                        onFocusGroup(focusedGroup == group.id ? nil : group.id)
                    }
                }
            }
            .padding(.horizontal, 12)
        }
        .scrollIndicators(.never)
    }

    private func chip(_ title: String, keys: [SiteKey], isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                HStack(spacing: -3) {
                    ForEach(Array(keys.prefix(3)), id: \.self) { key in
                        Circle().fill(tint(key)).frame(width: 7, height: 7)
                            .overlay(Circle().strokeBorder(palette.surface, lineWidth: 1))
                    }
                }
                Text(title).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
            }
            .foregroundStyle(isOn ? palette.primary : palette.secondary)
            .padding(.horizontal, 10).frame(height: 24)
            .background(Capsule().fill(isOn ? palette.primary.opacity(0.12) : palette.hover))
            .overlay(Capsule().strokeBorder(isOn ? palette.primary.opacity(0.2) : .clear, lineWidth: 1))
        }
        .buttonStyle(PressStyle(scale: 0.95))
    }

    // MARK: Sites

    @ViewBuilder
    private func siteCard(_ site: SidebarModel.SiteCard, index: Int) -> some View {
        let colour = tint(site.key)
        VStack(alignment: .leading, spacing: 1) {
            if site.isSingle, let page = site.pages.first {
                pageRow(page, site: site, single: true, colour: colour)
            } else {
                siteHeader(site, colour: colour)
                let pages = site.visiblePages
                if !pages.isEmpty {
                    HStack(alignment: .top, spacing: 0) {
                        // The guide that ties a site's pages to it, in the site's colour.
                        Capsule().fill(colour.opacity(0.45)).frame(width: 2).padding(.leading, 20).padding(.vertical, 4)
                        VStack(alignment: .leading, spacing: 1) {
                            ForEach(pages) { page in pageRow(page, site: site, single: false, colour: colour) }
                        }
                        .padding(.leading, 9)
                    }
                    .padding(.bottom, 3)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(site.isCurrent && !site.isSingle ? colour.opacity(0.07) : .clear)
        )
        // Dropping in the thin gap above a site moves the dragged site there.
        .overlay(alignment: .top) {
            ZStack {
                Color.clear.frame(height: 10).contentShape(Rectangle())
                if dropTarget == site.id { Capsule().fill(accent).frame(height: 2).transition(.opacity) }
            }
            .offset(y: -6)
            .dropDestination(for: SidebarDragItem.self) { items, _ in
                dropTarget = nil
                guard let dragged = items.first?.site, dragged != site.id else { return false }
                onAction(.moveSite(dragged, toIndex: index))
                return true
            } isTargeted: { dropTarget = $0 ? site.id : (dropTarget == site.id ? nil : dropTarget) }
        }
        .draggable(SidebarDragItem(site: site.id, page: site.pages.first { $0.isCurrent }?.id ?? site.pages[0].id)) {
            Label(site.name, systemImage: "globe").padding(6).background(.regularMaterial, in: .rect(cornerRadius: 8))
        }
        .contextMenu { siteMenu(site) }
    }

    private func siteIcon(_ key: SiteKey, name: String, colour: Color, faded: Bool = false) -> some View {
        SiteIconView(key: key, name: name, image: icon(key), size: 15)
            .frame(width: 26, height: 26)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(colour.opacity(faded ? 0.08 : 0.18)))
    }

    private func siteHeader(_ site: SidebarModel.SiteCard, colour: Color) -> some View {
        let key = "site\(site.id.raw)"
        let freshest = site.pages.map(\.lastUsed).max() ?? .distantPast
        return HStack(spacing: 9) {
            siteIcon(site.key, name: site.name, colour: colour)
            Text(site.name)
                .font(Brand.display(13.5, weight: .semibold))
                .foregroundStyle(palette.primary)
                .lineLimit(1)
            if site.isKept {
                Image(systemName: "pin.fill").font(.system(size: 8)).foregroundStyle(colour).help("Kept: never fades")
            }
            Spacer(minLength: 4)
            if hovered == key || site.isFolded {
                Button { onAction(.toggleFold(site.id)) } label: {
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(site.visiblePages.isEmpty ? -90 : 0))
                        .foregroundStyle(palette.tertiary).frame(width: 18, height: 18).contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .help(site.isFolded ? "Unfold" : "Fold")
                .transition(.opacity)
            }
            Text("\(site.pages.count)")
                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                .foregroundStyle(colour)
                .padding(.horizontal, 7).frame(height: 18)
                .background(Capsule().fill(colour.opacity(0.14)))
                .contentTransition(.numericText())
        }
        .padding(.leading, 7).padding(.trailing, 8)
        .frame(height: 36)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(hovered == key ? palette.hover : .clear))
        .contentShape(Rectangle())
        .onTapGesture { onAction(.selectSite(site.id)) }
        .onHover { hovered = $0 ? key : (hovered == key ? nil : hovered) }
        .opacity(site.fade == .fading ? 0.6 : Freshness.opacity(lastUsed: freshest, now: clock, isCurrent: site.isCurrent, kept: site.isKept))
    }

    private func pageRow(_ page: SidebarModel.PageRow, site: SidebarModel.SiteCard, single: Bool, colour: Color) -> some View {
        let key = "page\(page.id.raw)"
        let isHovered = hovered == key
        let shape = RoundedRectangle(cornerRadius: single ? 11 : 8, style: .continuous)
        return HStack(spacing: 9) {
            if single { siteIcon(site.key, name: site.name, colour: colour, faded: page.fade == .fading) }
            VStack(alignment: .leading, spacing: 1) {
                Text(page.name)
                    .font(.system(size: 13, weight: page.isCurrent ? .semibold : .regular))
                    .foregroundStyle(palette.primary)
                    .lineLimit(1)
                if single, site.name.caseInsensitiveCompare(page.name) != .orderedSame {
                    Text(site.name).font(.system(size: 10.5)).foregroundStyle(palette.tertiary).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if let state = sound(page.id), let onToggleMute {
                Button { onToggleMute(page.id) } label: {
                    Image(systemName: state == .muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 10)).foregroundStyle(state == .muted ? palette.tertiary : colour)
                        .frame(width: 18, height: 18).contentShape(Rectangle())
                }
                .buttonStyle(PressStyle(scale: 0.85))
                .help(state == .muted ? "Unmute" : "Mute")
            }
            if let role = page.splitRole {
                Image(systemName: role == .leading ? "rectangle.lefthalf.filled" : "rectangle.righthalf.filled")
                    .font(.system(size: 10)).foregroundStyle(colour).help("In split view")
            }
            if isHovered {
                Button { onAction(.closePage(page.id)) } label: {
                    Image(systemName: "xmark").font(.system(size: 8.5, weight: .bold)).foregroundStyle(palette.secondary)
                        .frame(width: 18, height: 18).background(Circle().fill(palette.hover))
                }
                .buttonStyle(PressStyle(scale: 0.85))
                .help("Close page (⌘W)")
                .transition(.scale.combined(with: .opacity))
            } else if let n = page.shortcut, !page.isCurrent {
                Text("⌘\(n)").font(.system(size: 10, design: .rounded)).foregroundStyle(palette.tertiary)
            }
        }
        .padding(.leading, single ? 7 : 10).padding(.trailing, 7)
        .frame(height: single ? 40 : 30)
        // The current page's highlight glides from row to row.
        .background {
            if page.isCurrent {
                shape.fill(colour.opacity(0.20)).matchedGeometryEffect(id: "current", in: selection)
            } else if isHovered {
                shape.fill(palette.hover)
            }
        }
        .overlay(alignment: .leading) {
            if page.isCurrent { Capsule().fill(colour).frame(width: 3, height: single ? 18 : 14).offset(x: -1) }
        }
        // Pages about to fade: the bar's dashed outline.
        .overlay(shape.strokeBorder(page.fade == .fading ? palette.tertiary : .clear, style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
        .opacity(page.fade == .fading && !page.isCurrent ? 0.55
                 : Freshness.opacity(lastUsed: page.lastUsed, now: clock, isCurrent: page.isCurrent, kept: site.isKept))
        // Drop another page here to see the two side by side.
        .overlay {
            if splitTarget == page.id {
                shape.strokeBorder(accent, lineWidth: 2)
                    .overlay(alignment: .trailing) {
                        Label("Split", systemImage: "rectangle.split.2x1").font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.white).padding(.horizontal, 7).frame(height: 18)
                            .background(Capsule().fill(accent)).padding(.trailing, 6)
                    }
                    .transition(.opacity)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { onAction(.selectPage(page.id)) }
        .onHover { hovered = $0 ? key : (hovered == key ? nil : hovered) }
        .draggable(SidebarDragItem(site: site.id, page: page.id)) {
            Label(page.name, systemImage: "doc").padding(6).background(.regularMaterial, in: .rect(cornerRadius: 8))
        }
        .dropDestination(for: SidebarDragItem.self) { items, _ in
            splitTarget = nil
            guard let dragged = items.first?.page, dragged != page.id else { return false }
            onAction(.splitPages(dragged, onto: page.id))
            return true
        } isTargeted: { splitTarget = $0 ? page.id : (splitTarget == page.id ? nil : splitTarget) }
        .contextMenu { pageMenu(page, site: site) }
    }

    @ViewBuilder
    private func siteMenu(_ site: SidebarModel.SiteCard) -> some View {
        Button(site.isKept ? "Let It Fade" : "Keep") { onAction(.setKept(site.id, !site.isKept)) }
        Button("Pin") { onAction(.pinSite(site.id)) }
        if !site.isSingle { Button(site.isFolded ? "Unfold" : "Fold") { onAction(.toggleFold(site.id)) } }
        Divider()
        moveToSpace { .moveSiteToSpace(site.id, $0) }
        Button("Put Away") { onAction(.shelveSite(site.id)) }
        Button("Close \(site.isSingle ? "Page" : "All \(site.pages.count) Pages")") { onAction(.closeSite(site.id)) }
    }

    @ViewBuilder
    private func moveToSpace(_ action: @escaping (SpaceID) -> BarAction) -> some View {
        if !otherSpaces.isEmpty {
            Menu("Move to Space") {
                ForEach(otherSpaces) { space in Button(space.name) { onAction(action(space.id)) } }
            }
        }
    }

    @ViewBuilder
    private func pageMenu(_ page: SidebarModel.PageRow, site: SidebarModel.SiteCard) -> some View {
        if !page.isCurrent, model.selected != nil { Button("Split View with Current Page") { onAction(.splitWithCurrent(page.id)) } }
        if page.splitRole != nil { Button("End Split View") { onAction(.endSplit) } }
        if let onToggleMute, let onMuteSite {
            if siteMuted(site.key) {
                Button("Unmute \(site.name)") { onMuteSite(site.key, false) }
            } else {
                Button(sound(page.id) == .muted ? "Unmute Page" : "Mute Page") { onToggleMute(page.id) }
                Button("Mute \(site.name)") { onMuteSite(site.key, true) }
            }
            Divider()
        }
        siteMenu(site)
        Divider()
        Button("Close Page") { onAction(.closePage(page.id)) }
    }

    // MARK: Downloads

    /// Running downloads, and a moment's confirmation when one lands.
    @ViewBuilder
    private var downloadsArea: some View {
        let running = Array(downloads.running.prefix(3))
        VStack(alignment: .leading, spacing: 4) {
            if let name = downloads.justFinished {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Brand.sky).font(.system(size: 13))
                        .symbolEffect(.bounce, value: name)
                    Text("Saved \(name)").font(.system(size: 12)).foregroundStyle(palette.primary).lineLimit(1)
                }
                .padding(.horizontal, 10).frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Brand.blue.opacity(0.12)))
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            ForEach(running) { item in
                Button { onAction(.openDownloads) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Image(systemName: "arrow.down.circle").font(.system(size: 11)).foregroundStyle(accent)
                            Text(item.filename).font(.system(size: 12)).foregroundStyle(palette.primary).lineLimit(1)
                            Spacer()
                            if let p = item.progress {
                                Text("\(Int(p * 100))%").font(.system(size: 10.5, design: .rounded)).foregroundStyle(palette.tertiary)
                                    .contentTransition(.numericText())
                            }
                        }
                        ProgressView(value: item.progress ?? 0).progressViewStyle(.linear).tint(accent).controlSize(.mini)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(palette.hover))
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle(scale: 0.98))
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, running.isEmpty && downloads.justFinished == nil ? 0 : 6)
        .animation(Self.spring, value: downloads)
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 2) {
            // The same tray as the bar's shelf button.
            badged(shelfCount) { iconButton("tray", help: "Shelf: pages put away (⇧⌘L)") { onAction(.openShelf) } }
            downloadsButton
            iconButton("book", help: "Bookmarks (⌥⌘B)", action: onBookmarks)
            iconButton("clock.arrow.circlepath", help: "History (⌘Y)", action: onHistory)
            extensions
            Spacer()
            iconButton("gearshape", help: "Settings (⌘,)", action: onSettings)
        }
        .padding(.horizontal, 10)
        .frame(height: 44)
        .overlay(alignment: .top) { Rectangle().fill(palette.hairline).frame(height: 1).padding(.horizontal, 12) }
    }

    /// The downloads button: a ring that fills while files arrive.
    private var downloadsButton: some View {
        Button { onAction(.openDownloads) } label: {
            ZStack {
                if let progress = downloads.bar?.progress, (downloads.bar?.runningCount ?? 0) > 0 {
                    Circle().stroke(palette.hairline, lineWidth: 2).frame(width: 20, height: 20)
                    Circle().trim(from: 0, to: progress).stroke(accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90)).frame(width: 20, height: 20)
                        .animation(.easeOut(duration: 0.3), value: progress)
                    Image(systemName: "arrow.down").font(.system(size: 8.5, weight: .bold)).foregroundStyle(accent)
                } else {
                    Image(systemName: "arrow.down.circle").font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(downloads.bar == nil ? palette.secondary : accent)
                }
            }
            .frame(width: 28, height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.88))
        .help("Downloads (⌥⌘J)")
    }

    private func badged<Content: View>(_ count: Int, @ViewBuilder _ content: () -> Content) -> some View {
        ZStack(alignment: .topTrailing) {
            content()
            if count > 0 {
                Text("\(min(count, 99))").font(.system(size: 8.5, weight: .bold, design: .rounded))
                    .foregroundStyle(.white).padding(.horizontal, 3).frame(minWidth: 13, minHeight: 13)
                    .background(Capsule().fill(accent)).offset(x: 2, y: 0)
                    .transition(.scale.combined(with: .opacity))
            }
        }
    }

    // MARK: Rail (collapsed)

    private var rail: some View {
        VStack(spacing: 8) {
            Spacer().frame(height: 30)   // traffic lights
            iconButton("sidebar.left", help: "Expand sidebar (⌃⌘S)", action: onToggleCollapsed)
            iconButton("magnifyingglass", help: "Search (⌘L)") { onAction(.openCommandBar) }
            ScrollView(.vertical) {
                VStack(spacing: 7) {
                    let pins = model.rail.filter { if case .pin = $0.kind { true } else { false } }
                    let sites = model.rail.filter { if case .site = $0.kind { true } else { false } }
                    ForEach(pins) { railTile($0) }
                    if !pins.isEmpty {
                        RoundedRectangle(cornerRadius: 2).fill(palette.primary.opacity(0.82)).frame(width: 40, height: 5)
                            .padding(.bottom, 4)
                    }
                    ForEach(sites) { railTile($0).transition(.scale.combined(with: .opacity)) }
                }
                .padding(.vertical, 6)
            }
            .scrollIndicators(.never)
            if let railSpace { railSpace }
            iconButton("plus", help: "New page (⌘T)") { onAction(.newPage) }
            pinnedExtensions
            downloadsButton
            badged(shelfCount) { iconButton("tray", help: "Shelf (⇧⌘L)") { onAction(.openShelf) } }
                .padding(.bottom, 8)
        }
        .frame(width: ContentGeometry.railWidth)
        .frame(maxHeight: .infinity)
    }

    private func railTile(_ item: SidebarModel.RailItem) -> some View {
        let colour = tint(item.key)
        let key = "rail\(item.id)"
        return Button {
            switch item.kind {
            case .pin(let id): onAction(.selectPin(id))
            case .site(let id): onAction(.selectSite(id))
            }
        } label: {
            SiteIconView(key: item.key, name: item.name, image: icon(item.key), size: 18)
                .frame(width: 40, height: 40)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(colour.opacity(item.isCurrent ? 0.32 : (hovered == key ? 0.24 : 0.14))))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(item.isCurrent ? colour.opacity(0.85) : .clear, lineWidth: 1.5))
                .overlay(alignment: .bottomTrailing) {
                    if item.pageCount > 1 {
                        Text("\(item.pageCount)").font(.system(size: 8.5, weight: .bold, design: .rounded))
                            .foregroundStyle(.white).padding(.horizontal, 4).frame(minHeight: 13)
                            .background(Capsule().fill(colour)).offset(x: 3, y: 3)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.9))
        .onHover { hovered = $0 ? key : (hovered == key ? nil : hovered) }
        .help(item.name)
    }

    // MARK: Pieces

    private func iconButton(_ symbol: String, help: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        let key = "icon\(symbol)\(help)"
        return Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(enabled ? (hovered == key ? palette.primary : palette.secondary) : palette.tertiary.opacity(0.6))
                .frame(width: 28, height: 28)
                .background(Circle().fill(hovered == key && enabled ? palette.hover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.86))
        .disabled(!enabled)
        .help(help)
        .onHover { hovered = $0 ? key : (hovered == key ? nil : hovered) }
    }
}

/// Buttons give a little under the finger: they shrink while pressed and spring back.
struct PressStyle: ButtonStyle {
    var scale: CGFloat = 0.94

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .brightness(configuration.isPressed ? -0.03 : 0)
            .animation(.spring(response: 0.22, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

/// A site or page dragged in the sidebar: onto a gap it reorders sites, onto a page it splits.
struct SidebarDragItem: Codable, Transferable {
    let siteRaw: UUID
    let pageRaw: UUID
    init(site: SiteID, page: PageID) { siteRaw = site.raw; pageRaw = page.raw }
    var site: SiteID { SiteID(siteRaw) }
    var page: PageID { PageID(pageRaw) }
    static var transferRepresentation: some TransferRepresentation { CodableRepresentation(contentType: .plinthSite) }
}

struct PinDragItem: Codable, Transferable {
    let id: String
    static var transferRepresentation: some TransferRepresentation { CodableRepresentation(contentType: .plinthPin) }
}

extension UTType {
    static let plinthSite = UTType(exportedAs: "io.github.emadabdelhamied.lintel.site")
    static let plinthPin = UTType(exportedAs: "io.github.emadabdelhamied.lintel.pin")
}

/// "Group YouTube & Google?" sized for the sidebar column: the question wraps over two lines and the
/// buttons sit under it, so it never asks for more width than the column has.
struct SidebarGroupSuggestion: View {
    let suggestion: GroupSuggestion
    let palette: ShellPalette
    let accent: Color
    let icon: (SiteKey) -> NSImage?
    let onGroup: () -> Void
    let onNotNow: () -> Void
    var onNeverSuggest: (() -> Void)? = nil

    static func question(_ names: [String]) -> String {
        let joined: String
        switch names.count {
        case 0: joined = "these sites"
        case 1: joined = names[0]
        default: joined = names.dropLast().joined(separator: ", ") + " & " + names[names.count - 1]
        }
        return "Group \(joined)?"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                HStack(spacing: -4) {
                    ForEach(Array(suggestion.keys.prefix(3)), id: \.self) { key in
                        Group {
                            if let image = icon(key) { Image(nsImage: image).resizable().interpolation(.high) }
                            else { Circle().fill(palette.hover) }
                        }
                        .frame(width: 16, height: 16)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }
                }
                .padding(.top, 1)
                Text(Self.question(suggestion.siteNames))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(palette.primary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let onNeverSuggest {
                    GroupSuggestionMenu(color: palette.secondary, onNotNow: onNotNow, onNeverSuggest: onNeverSuggest)
                        .padding(.top, -3).padding(.trailing, -3)
                }
            }
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                Button(action: onNotNow) {
                    Text("Not now").font(.system(size: 12, weight: .medium)).foregroundStyle(palette.secondary)
                        .padding(.horizontal, 10).frame(height: 24)
                        .background(Capsule().fill(palette.hover)).contentShape(Capsule())
                }
                .buttonStyle(PressStyle(scale: 0.95))
                Button(action: onGroup) {
                    Text("Group").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 12).frame(height: 24)
                        .background(Capsule().fill(accent)).contentShape(Capsule())
                }
                .buttonStyle(PressStyle(scale: 0.95))
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(palette.raised))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))
        .groupSuggestionContextMenu(onNotNow: onNotNow, onNeverSuggest: onNeverSuggest)
    }
}

/// The address: the site's icon and colour, its host (and its path while hovered), and ⌘L, with loading
/// along its foot. The sidebar shows it at the top; with the address above the page, `AddressStrip` does.
struct AddressField: View {
    let current: SidebarView.Current?
    let colour: Color
    let icon: NSImage?
    let palette: ShellPalette
    let progress: Double?
    let onOpen: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 9) {
                Group {
                    if let current {
                        SiteIconView(key: current.key, name: current.url.host ?? "", image: icon, size: 14)
                    } else {
                        Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .semibold)).foregroundStyle(palette.secondary)
                    }
                }
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(colour.opacity(current == nil ? 0 : 0.2)))
                if let current {
                    let (host, path) = SidebarView.addressParts(current.url)
                    (Text(host).foregroundStyle(palette.primary)
                        + Text(isHovered ? path : "").foregroundStyle(palette.tertiary))
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1).truncationMode(.tail)
                } else {
                    Text("Search or enter address").font(.system(size: 13)).foregroundStyle(palette.tertiary)
                }
                Spacer(minLength: 4)
                Text("⌘L").font(.system(size: 10.5, weight: .medium, design: .rounded)).foregroundStyle(palette.tertiary)
            }
            .padding(.leading, 6).padding(.trailing, 10)
            .frame(height: AddressField.height)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(palette.raised.opacity(isHovered ? 1 : 0.75))
            )
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isHovered ? colour.opacity(0.55) : palette.hairline, lineWidth: 1))
            // Loading runs along the field's foot, in the site's colour.
            .overlay(alignment: .bottomLeading) {
                if let progress {
                    GeometryReader { g in
                        Capsule().fill(Brand.skyAcross).frame(width: max(10, (g.size.width - 20) * progress), height: 2)
                            .offset(x: 10, y: g.size.height - 2.5)
                            .animation(.easeOut(duration: 0.2), value: progress)
                    }
                    .transition(.opacity)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.985))
        .onHover { isHovered = $0 }
        .help(current?.url.absoluteString ?? "Search or enter address (⌘L)")
        .animation(.easeInOut(duration: 0.2), value: current)
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }

    static let height: CGFloat = 38
}
