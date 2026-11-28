import AppKit
import SwiftUI
import PlinthExtensions
import PlinthModel

/// Plinth's extension toolbar: the pinned buttons with their badges, and the puzzle-piece menu. The dock
/// layout has them along the top; the sidebar has the buttons under the address and the puzzle piece in
/// its footer, and both in its rail.

/// One entry of a button's own menu (right-click, or a click on a greyed button).
struct ExtensionMenuEntry: Identifiable {
    var title: String
    var isEnabled = true
    var startsGroup = false
    var run: () -> Void = {}
    var id: String { title }
}

extension ExtensionsController {
    func menuEntries(for item: InstalledExtension, in window: WindowID) -> [ExtensionMenuEntry] {
        guard let state = profile(for: window) else { return [] }
        let pinned = state.pins.isPinned(item.id)
        return [
            ExtensionMenuEntry(title: "Options", isEnabled: item.isEnabled && item.optionsURL != nil) {
                self.openOptions(item.id, in: window)
            },
            ExtensionMenuEntry(title: pinned ? "Unpin from Toolbar" : "Pin to Toolbar", isEnabled: item.isEnabled) {
                self.setPinned(item.id, !pinned, in: window)
            },
            ExtensionMenuEntry(title: item.isEnabled ? "Turn Off" : "Turn On", isEnabled: item.canModify, startsGroup: true) {
                self.setEnabled(item.id, !item.isEnabled, in: window)
            },
            ExtensionMenuEntry(title: "Remove from Plinth…", isEnabled: item.canModify) { self.remove(item.id, in: window) },
            ExtensionMenuEntry(title: "Manage Extensions", startsGroup: true) { self.app.menuManageExtensions(nil) },
        ]
    }

    /// The same menu at a button, for a click that has nothing else to do.
    func showMenu(for item: InstalledExtension, in window: WindowID, anchor: NSRect) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let name = NSMenuItem(title: item.name, action: nil, keyEquivalent: "")
        name.isEnabled = false
        menu.addItem(name)
        menu.addItem(.separator())
        for entry in menuEntries(for: item, in: window) {
            if entry.startsGroup { menu.addItem(.separator()) }
            menu.addItem(ClosureMenuItem(entry))
        }
        // From the run loop, not from a task: an open menu holds whatever opened it until it closes.
        RunLoop.main.perform(inModes: [.default]) {
            MainActor.assumeIsolated {
                _ = menu.popUp(positioning: nil, at: NSPoint(x: anchor.minX, y: anchor.minY - 4), in: nil)
            }
        }
    }

    /// The most buttons the dock's top strip shows; the rest stay in the menu.
    static let stripLimit = 10

    /// The width of the dock layout's buttons at the top right, which a double-click mustn't zoom.
    func stripWidth(in window: WindowID) -> CGFloat {
        let pinned = min(profile(for: window)?.toolbar.count ?? 0, Self.stripLimit)
        return 48 + CGFloat(pinned) * 30
    }
}

private final class ClosureMenuItem: NSMenuItem {
    private let run: () -> Void

    init(_ entry: ExtensionMenuEntry) {
        run = entry.run
        super.init(title: entry.title, action: #selector(choose), keyEquivalent: "")
        target = self
        isEnabled = entry.isEnabled
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func choose() { run() }
}

/// An extension's icon, read from its folder once.
struct ExtensionIcon: View {
    let item: InstalledExtension
    var size: CGFloat = 18
    @MainActor private static var cache: [URL: NSImage] = [:]

    @MainActor static func image(_ item: InstalledExtension) -> NSImage? {
        guard let file = item.iconFile else { return nil }
        if let image = cache[file] { return image }
        let image = NSImage(contentsOf: file)
        cache[file] = image
        return image
    }

    var body: some View {
        Group {
            if let image = Self.image(item) {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else {
                // Chrome's stand-in: the first letter on a tile.
                RoundedRectangle(cornerRadius: size * 0.26, style: .continuous).fill(Brand.blue.opacity(0.8))
                    .overlay(Text(item.name.prefix(1).uppercased())
                        .font(.system(size: size * 0.6, weight: .bold, design: .rounded)).foregroundStyle(.white))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Where a view is on screen, whichever of Plinth's windows (main or overlay) draws it.
@MainActor
final class ScreenAnchor {
    weak var view: NSView?
    var frame: NSRect? {
        guard let view, let window = view.window else { return nil }
        return window.convertToScreen(view.convert(view.bounds, to: nil))
    }
}

private struct ScreenAnchorView: NSViewRepresentable {
    let anchor: ScreenAnchor

    private final class PassingView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> NSView {
        let view = PassingView()
        anchor.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { anchor.view = view }
}

private extension Color {
    init(_ badge: BadgeColor) {
        self.init(.sRGB, red: Double(badge.red) / 255, green: Double(badge.green) / 255, blue: Double(badge.blue) / 255,
                  opacity: Double(badge.alpha) / 255)
    }
}

/// A pinned extension's button: its icon, badge and tooltip, greyed where the extension is off for the page.
struct ExtensionActionButton: View {
    let app: ChromiumApp
    let controller: BrowserWindowController
    let item: InstalledExtension
    let palette: ShellPalette
    var side: CGFloat = 28
    @State private var anchor = ScreenAnchor()
    @State private var hovered = false

    var body: some View {
        let window = controller.windowID
        let state = app.extensions.state(of: item.id, in: window)
        let greyed = !item.hasAction || state?.isEnabled == false
        let open = app.extensions.openPopupID == item.id
        let tooltip = ExtensionsController.accessibleTitle(item, state: state)
        Button {
            guard let frame = anchor.frame else { return }
            app.extensions.activate(item.id, in: window, anchor: frame)
        } label: {
            ExtensionIcon(item: item, size: 17)
                .grayscale(greyed ? 1 : 0)
                .opacity(greyed ? 0.45 : 1)
                .frame(width: side, height: side)
                .background(Circle().fill(open || hovered ? palette.hover : .clear))
                .overlay(alignment: .bottomTrailing) { badge(state) }
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.86))
        .background(ScreenAnchorView(anchor: anchor))
        .onHover { hovered = $0 }
        .help(tooltip)
        .accessibilityLabel(tooltip)
        .accessibilityValue(state?.shownBadge ?? "")
        .contextMenu {
            Text(item.name)
            Divider()
            ForEach(app.extensions.menuEntries(for: item, in: window)) { entry in
                if entry.startsGroup { Divider() }
                Button(entry.title, action: entry.run).disabled(!entry.isEnabled)
            }
        }
    }

    @ViewBuilder
    private func badge(_ state: ActionState?) -> some View {
        if let state, !state.shownBadge.isEmpty {
            Text(state.shownBadge)
                .font(.system(size: 8, weight: .bold, design: .rounded))
                .foregroundStyle(Color(state.foreground))
                .lineLimit(1).fixedSize()
                .padding(.horizontal, 2.5)
                .frame(minWidth: 11, minHeight: 11)
                .background(RoundedRectangle(cornerRadius: 3.5, style: .continuous).fill(Color(state.background)))
                .offset(x: 1, y: 0)
                .allowsHitTesting(false)
        }
    }
}

extension ExtensionsController {
    static func accessibleTitle(_ item: InstalledExtension, state: ActionState?) -> String {
        let title = ToolbarClick.tooltip(item, state: state)
        return state?.isEnabled == false ? "\(title) (not available on this page)" : title
    }
}

/// The dock layout's buttons at the top right.
struct ExtensionStrip: View {
    let app: ChromiumApp
    let controller: BrowserWindowController
    let palette: ShellPalette

    var body: some View {
        let pinned = app.extensions.profile(for: controller.windowID)?.toolbar ?? []
        HStack(spacing: 2) {
            ForEach(pinned.prefix(ExtensionsController.stripLimit)) { item in
                ExtensionActionButton(app: app, controller: controller, item: item, palette: palette)
            }
            ExtensionsButton(app: app, controller: controller, palette: palette)
        }
    }
}

/// The sidebar's pinned buttons: rows under the address, or a column in the rail.
struct PinnedExtensions: View {
    let app: ChromiumApp
    let controller: BrowserWindowController
    let palette: ShellPalette
    var rail = false

    var body: some View {
        let pinned = app.extensions.profile(for: controller.windowID)?.toolbar ?? []
        if rail {
            VStack(spacing: 4) {
                ForEach(pinned.prefix(5)) { item in
                    ExtensionActionButton(app: app, controller: controller, item: item, palette: palette)
                }
                ExtensionsButton(app: app, controller: controller, palette: palette)
            }
        } else if !pinned.isEmpty {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 30, maximum: 36), spacing: 2)], alignment: .leading, spacing: 2) {
                ForEach(pinned) { item in
                    ExtensionActionButton(app: app, controller: controller, item: item, palette: palette, side: 30)
                }
            }
            .padding(.horizontal, 10).padding(.top, 8)
        }
    }
}

/// The puzzle-piece button: a menu of installed extensions, to run, pin and manage them.
struct ExtensionsButton: View {
    let app: ChromiumApp
    let controller: BrowserWindowController
    let palette: ShellPalette
    @State private var showing = false
    @State private var anchor = ScreenAnchor()

    var body: some View {
        let window = controller.windowID
        Button {
            app.extensions.refresh(window: window)
            showing.toggle()
        } label: {
            Image(systemName: "puzzlepiece.extension")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(palette.secondary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Extensions")
        .accessibilityLabel("Extensions")
        .background(ScreenAnchorView(anchor: anchor))
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            ExtensionsMenu(app: app, window: window,
                           onOpen: { item in
                               showing = false
                               guard let frame = anchor.frame else { return }
                               // After the popover has gone, so the popup can take the keyboard.
                               DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                   app.extensions.activate(item.id, in: window, anchor: frame)
                               }
                           },
                           close: { showing = false })
        }
        .frame(width: 28, height: 28)
        .onChange(of: app.extensions.menuRequest) { _, request in
            if request?.window == window { showing = request?.show == true }
        }
    }
}

struct ExtensionsMenu: View {
    let app: ChromiumApp
    let window: WindowID
    let onOpen: (InstalledExtension) -> Void
    let close: () -> Void

    var body: some View {
        let state = app.extensions.profile(for: window)
        let items = state?.items ?? []
        let on = items.filter(\.isEnabled), off = items.filter { !$0.isEnabled }
        VStack(alignment: .leading, spacing: 2) {
            Text("Extensions").font(Brand.display(13, weight: .bold))
                .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 4)
                .accessibilityAddTraits(.isHeader)
            if state == nil {
                note("Extensions are off in private windows.")
            } else if items.isEmpty {
                note("No extensions yet. Chrome Web Store extensions work in Plinth.")
            }
            if items.count > 9 {
                ScrollView { rows(on, off, state) }.frame(height: 360)
            } else {
                rows(on, off, state)
            }
            Divider().padding(.vertical, 4)
            footer("Get Extensions…", "plus") { app.menuGetExtensions(nil) }
            footer("Manage Extensions", "gearshape") { app.menuManageExtensions(nil) }
                .padding(.bottom, 6)
        }
        .frame(width: 300)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12).padding(.vertical, 6)
    }

    private func rows(_ on: [InstalledExtension], _ off: [InstalledExtension], _ state: ExtensionProfile?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(on) { row($0, pinned: state?.pins.isPinned($0.id) == true) }
            if !off.isEmpty {
                Text("Turned off").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 2)
                ForEach(off) { row($0, pinned: false) }
            }
        }
    }

    private func row(_ item: InstalledExtension, pinned: Bool) -> some View {
        HStack(spacing: 4) {
            Button { onOpen(item) } label: {
                HStack(spacing: 10) {
                    ExtensionIcon(item: item)
                        .grayscale(item.isEnabled ? 0 : 1).opacity(item.isEnabled ? 1 : 0.5)
                    Text(item.name).font(.system(size: 13)).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.leading, 8).frame(height: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!item.isEnabled || !item.hasAction)
            .help(item.hasAction ? item.name : "\(item.name) has no toolbar button")
            if item.isEnabled {
                Button { app.extensions.setPinned(item.id, !pinned, in: window) } label: {
                    Image(systemName: pinned ? "pin.fill" : "pin").font(.system(size: 11.5))
                        .foregroundStyle(pinned ? AnyShapeStyle(Brand.blue) : AnyShapeStyle(.secondary))
                        .frame(width: 26, height: 26).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(pinned ? "Unpin from toolbar" : "Pin to toolbar")
                .accessibilityLabel(pinned ? "Unpin \(item.name)" : "Pin \(item.name)")
            } else if item.canModify {
                Button("Turn On") { app.extensions.setEnabled(item.id, true, in: window) }
                    .controlSize(.small)
            }
            Menu {
                ForEach(app.extensions.menuEntries(for: item, in: window)) { entry in
                    if entry.startsGroup { Divider() }
                    Button(entry.title) { close(); entry.run() }.disabled(!entry.isEnabled)
                }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 12))
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden)
            .frame(width: 26, height: 26)
            .accessibilityLabel("More for \(item.name)")
        }
        .padding(.horizontal, 4)
    }

    private func footer(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button {
            close()
            action()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 11.5)).foregroundStyle(.secondary).frame(width: 18)
                Text(title).font(.system(size: 13))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
