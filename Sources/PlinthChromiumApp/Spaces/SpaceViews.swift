import AppKit
import SwiftUI
import UniformTypeIdentifiers
import PlinthModel
import PlinthSidebar

/// What a space's context menu offers, wherever its icon is.
struct SpaceMenuItems: View {
    let app: ChromiumApp
    let window: WindowID
    let space: Space

    var body: some View {
        let spaces = app.store.spaces
        let index = spaces.firstIndex { $0.id == space.id } ?? 0
        Button("Edit Space…") { app.editSpace(space.id, in: window) }
        Button("New Space…") { app.newSpace(in: window) }
        if spaces.count > 1 {
            Divider()
            Button("Move Left") { app.store.moveSpace(space.id, toIndex: index - 1) }.disabled(index == 0)
            Button("Move Right") { app.store.moveSpace(space.id, toIndex: index + 1) }.disabled(index == spaces.count - 1)
            Divider()
            Button("Delete Space…", role: .destructive) { app.confirmDeleteSpace(space.id) }
        }
    }
}

/// One space in a switcher. Dropping a site or pin on it moves that there.
struct SpaceButton: View {
    let app: ChromiumApp
    let window: WindowID
    let space: Space
    let isCurrent: Bool
    let palette: ShellPalette
    var size: CGFloat = 28
    @State private var hovered = false
    @State private var targeted = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let colour = space.colours.first.flatMap { SpaceStyle.accent($0, dark: scheme == .dark) } ?? app.accent(scheme)
        let number = app.store.spaces.firstIndex { $0.id == space.id }.map { $0 + 1 } ?? 0
        Button { app.switchSpace(space.id, in: window) } label: {
            SpaceIcon(space: space, size: size * 0.46)
                .foregroundStyle(isCurrent || hovered ? colour : palette.tertiary)
                .frame(width: size, height: size)
                .background(RoundedRectangle(cornerRadius: size * 0.32, style: .continuous)
                    .fill(isCurrent ? colour.opacity(0.18) : (hovered ? palette.hover : .clear)))
                .overlay(RoundedRectangle(cornerRadius: size * 0.32, style: .continuous)
                    .strokeBorder(targeted ? colour : (isCurrent ? colour.opacity(0.55) : .clear), lineWidth: targeted ? 2 : 1))
                .scaleEffect(targeted ? 1.12 : 1)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.88))
        .onHover { hovered = $0 }
        .help(space.name + (number <= 9 ? "  ⌃\(number)" : ""))
        .accessibilityLabel("Space \(space.name)")
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .contextMenu { SpaceMenuItems(app: app, window: window, space: space) }
        .dropDestination(for: SidebarDragItem.self) { items, _ in
            targeted = false
            guard !isCurrent, let site = items.first?.site else { return false }
            app.store.moveSite(site, toSpace: space.id)
            return true
        } isTargeted: { targeted = $0 && !isCurrent }
        .dropDestination(for: PinDragItem.self) { items, _ in
            targeted = false
            guard !isCurrent, let id = items.first.flatMap({ UUID(uuidString: $0.id) }) else { return false }
            app.store.movePin(SiteID(id), toSpace: space.id)
            return true
        } isTargeted: { targeted = $0 && !isCurrent }
    }
}

/// The row of spaces at the foot of the sidebar.
struct SidebarSpaceBar: View {
    let app: ChromiumApp
    let window: WindowID
    let palette: ShellPalette
    @State private var addHovered = false

    var body: some View {
        let current = app.store.window(window)?.spaceID
        HStack(spacing: 0) {
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    ForEach(app.store.spaces) { space in
                        SpaceButton(app: app, window: window, space: space, isCurrent: space.id == current, palette: palette)
                    }
                }
                .padding(.horizontal, 10)
            }
            .scrollIndicators(.never)
            Button { app.newSpace(in: window) } label: {
                Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(addHovered ? palette.primary : palette.tertiary)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(addHovered ? palette.hover : .clear))
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle(scale: 0.88))
            .onHover { addHovered = $0 }
            .help("New space")
            .accessibilityLabel("New space")
            .padding(.trailing, 10)
        }
        .frame(height: 38)
    }
}

/// The name of the space on screen, above its pins. Clicking it opens the space's menu.
struct SidebarSpaceHeader: View {
    let app: ChromiumApp
    let window: WindowID
    let space: Space
    let palette: ShellPalette
    @State private var hovered = false

    var body: some View {
        Menu {
            SpaceMenuItems(app: app, window: window, space: space)
        } label: {
            HStack(spacing: 7) {
                SpaceIcon(space: space, size: 12)
                Text(space.name).font(Brand.display(13, weight: .bold)).lineLimit(1)
                if let profile = app.store.profile(space.profile), profile.name != space.name {
                    Text(profile.name).font(.system(size: 10, weight: .medium)).lineLimit(1)
                        .padding(.horizontal, 6).frame(height: 16)
                        .background(Capsule().fill(palette.hover))
                        .foregroundStyle(palette.tertiary)
                }
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(palette.tertiary)
                    .opacity(hovered ? 1 : 0)
                Spacer(minLength: 0)
            }
            .foregroundStyle(palette.primary)
            .padding(.horizontal, 8).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovered ? palette.hover : .clear))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .onHover { hovered = $0 }
        .accessibilityLabel("Space \(space.name), options")
    }
}

/// The switcher in the strip above the page, with the dock: the current space by name, the rest as icons.
struct DockSpaceSwitcher: View {
    let app: ChromiumApp
    let window: WindowID
    let palette: ShellPalette
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let current = app.store.window(window)?.spaceID
        let accent = app.spaceAccent(in: window, scheme)
        HStack(spacing: 3) {
            ForEach(app.store.spaces) { space in
                if space.id == current, app.store.spaces.count > 1 {
                    Menu {
                        SpaceMenuItems(app: app, window: window, space: space)
                    } label: {
                        HStack(spacing: 6) {
                            SpaceIcon(space: space, size: 11)
                            Text(space.name).font(Brand.display(12, weight: .bold)).lineLimit(1).fixedSize()
                        }
                        .foregroundStyle(accent)
                        .padding(.horizontal, 10).frame(height: 24)
                        .background(Capsule().fill(accent.opacity(0.16)))
                        .contentShape(Capsule())
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel("Space \(space.name), options")
                } else {
                    SpaceButton(app: app, window: window, space: space, isCurrent: space.id == current, palette: palette, size: 24)
                }
            }
            Button { app.newSpace(in: window) } label: {
                Image(systemName: "plus").font(.system(size: 10, weight: .semibold)).foregroundStyle(palette.tertiary)
                    .frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(PressStyle(scale: 0.88))
            .help("New space")
            .accessibilityLabel("New space")
        }
    }
}
