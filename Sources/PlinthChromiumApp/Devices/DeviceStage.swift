import SwiftUI
import PlinthModel

/// What Lintel's window draws for a framed page (DeviceFrames.swift): the device's bezel around the page's
/// window, and its toolbar above. Frames are SwiftUI's (from the top).
struct DeviceStage: View {
    /// One flat colour, so the corners drawn over the page's window (WindowRoot.swift) match it.
    static let bezel = Color(white: 0.11)

    let app: ChromiumApp
    let page: PageID
    let state: DeviceFrameState
    let room: CGRect
    let screen: CGRect
    let scale: CGFloat
    let radius: CGFloat
    let palette: ShellPalette
    @Environment(\.colorScheme) private var scheme

    /// The corner radius of the device's screen at this scale.
    static func screenRadius(_ profile: DeviceProfile, scale: CGFloat) -> CGFloat { max(4, profile.cornerRadius * scale) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            DeviceBackdrop(state: state, room: room, screen: screen, scale: scale, radius: radius, palette: palette)
            DeviceToolbar(app: app, page: page, state: state, scale: scale, palette: palette)
                .frame(width: room.width, height: DeviceLayout.topRoom)
                .offset(x: room.minX, y: room.minY)
        }
        .allowsHitTesting(true)
    }
}

/// The page's room and the device's bezel around its screen.
struct DeviceBackdrop: View {
    let state: DeviceFrameState
    let room: CGRect
    let screen: CGRect
    let scale: CGFloat
    let radius: CGFloat
    let palette: ShellPalette
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let bezel = state.profile.bezel
        let outer = DeviceStage.screenRadius(state.profile, scale: scale) + bezel
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(palette.raised)
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))
                .frame(width: room.width, height: room.height)
                .offset(x: room.minX, y: room.minY)
            RoundedRectangle(cornerRadius: outer, style: .continuous)
                .fill(DeviceStage.bezel)
                .overlay(RoundedRectangle(cornerRadius: outer, style: .continuous)
                    .strokeBorder(Color.white.opacity(scheme == .dark ? 0.16 : 0.10), lineWidth: 1))
                .shadow(color: .black.opacity(scheme == .dark ? 0.45 : 0.22), radius: 18, y: 8)
                .frame(width: screen.width + 2 * bezel, height: screen.height + 2 * bezel)
                .offset(x: screen.minX - bezel, y: screen.minY - bezel)
        }
    }
}

/// CEF ignores a page window's corner radius, and a phone's rounded bezel is thinner than its corners, so the
/// page's square corners would poke out past the bezel. The overlay (WindowRoot.swift) draws the backdrop again
/// over just those corners, around the screen's rounded shape.
struct DeviceScreenCorners: View {
    let state: DeviceFrameState
    let room: CGRect
    let screen: CGRect
    let scale: CGFloat
    let radius: CGFloat
    let palette: ShellPalette

    var body: some View {
        DeviceBackdrop(state: state, room: room, screen: screen, scale: scale, radius: radius, palette: palette)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .mask(ScreenCorners(screen: screen, radius: DeviceStage.screenRadius(state.profile, scale: scale))
                .fill(style: FillStyle(eoFill: true)))
            .allowsHitTesting(false)
    }

    /// The screen's rectangle less its rounded shape: four corner slivers.
    private struct ScreenCorners: Shape {
        let screen: CGRect
        let radius: CGFloat
        func path(in rect: CGRect) -> Path {
            var path = Path(screen)
            path.addRoundedRect(in: screen, cornerSize: CGSize(width: radius, height: radius), style: .continuous)
            return path
        }
    }
}

/// Above the device: which device, its size, its platform, turning it, its colour scheme, its zoom.
struct DeviceToolbar: View {
    let app: ChromiumApp
    let page: PageID
    let state: DeviceFrameState
    let scale: CGFloat
    let palette: ShellPalette
    @State private var width = ""
    @State private var height = ""

    var body: some View {
        let profile = state.profile
        let devices = app.devices
        HStack(spacing: 4) {
            Menu {
                Section("Phones") { ForEach(DeviceProfile.all.filter { $0.kind == .phone }) { item($0) } }
                Section("Tablets") { ForEach(DeviceProfile.all.filter { $0.kind == .tablet }) { item($0) } }
                Section("Screens") { ForEach(DeviceProfile.all.filter { $0.kind == .desktop }) { item($0) } }
                Divider()
                Button("Custom Size") { devices.update(page) { $0.profileID = DeviceProfile.customID } }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: symbol(profile.kind)).font(.system(size: 12, weight: .semibold))
                    Text(profile.name).font(Brand.display(13)).lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .bold)).foregroundStyle(palette.tertiary)
                }
                .foregroundStyle(palette.primary)
                .padding(.horizontal, 10).frame(height: 28)
                .contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("Show the page as another device")

            if state.profileID == DeviceProfile.customID {
                sizeField($width, current: state.customWidth) { v in devices.update(page) { $0.customWidth = v } }
                Text("×").foregroundStyle(palette.tertiary)
                sizeField($height, current: state.customHeight) { v in devices.update(page) { $0.customHeight = v } }
                Menu {
                    ForEach(DeviceProfile.Platform.allCases, id: \.self) { p in
                        Button(p.title) { devices.update(page) { $0.customPlatform = p } }
                    }
                } label: { pill(profile.platform.title, chevron: true) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                    .help("What the page is told it runs on")
            } else {
                Text("\(profile.width) × \(profile.height)")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(palette.secondary)
                    .padding(.horizontal, 4)
                pill(profile.platform.title, chevron: false)
                    .help(profile.isMobile ? "The page is told it runs on \(profile.platform.title), with touch" : "A desktop browser")
            }

            separator
            ToolbarIcon(symbol: "rotate.right", help: "Turn the device", palette: palette, selected: state.landscape) {
                devices.update(page) { $0.landscape.toggle() }
            }
            separator
            ForEach(DeviceFrameState.Scheme.allCases, id: \.self) { s in
                ToolbarIcon(symbol: s == .system ? "circle.lefthalf.filled" : s == .light ? "sun.max" : "moon",
                            help: s == .system ? "Colour scheme: as the Mac" : s == .light ? "Colour scheme: light" : "Colour scheme: dark",
                            palette: palette, selected: state.scheme == s) {
                    devices.update(page) { $0.scheme = s }
                }
            }
            separator
            Text("\(Int((scale * 100).rounded()))%")
                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(scale < 1 ? palette.secondary : palette.tertiary)
                .frame(minWidth: 38)
                .help(scale < 1 ? "Shown smaller to fit. The page still lays out at full size." : "Full size")
            ToolbarIcon(symbol: "xmark", help: "Stop showing the page as a device (⇧⌘M)", palette: palette, selected: false) {
                devices.unframe(page)
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 36)
        .background(Capsule().fill(palette.surface.opacity(0.92)))
        .overlay(Capsule().strokeBorder(palette.hairline, lineWidth: 1))
        .shadow(color: palette.pageShadow.opacity(0.35), radius: 6, y: 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func item(_ profile: DeviceProfile) -> some View {
        Button {
            app.devices.update(page) { $0.profileID = profile.id }
        } label: {
            Text(state.profileID == profile.id ? "✓ \(profile.name)" : profile.name)
            Text("\(profile.width) × \(profile.height) · \(profile.platform.title)")
        }
    }

    private func symbol(_ kind: DeviceProfile.Kind) -> String {
        switch kind {
        case .phone: "iphone"
        case .tablet: "ipad"
        case .desktop: "laptopcomputer"
        }
    }

    private var separator: some View {
        Rectangle().fill(palette.hairline).frame(width: 1, height: 18).padding(.horizontal, 3)
    }

    private func pill(_ text: String, chevron: Bool) -> some View {
        HStack(spacing: 3) {
            Text(text).font(.system(size: 11, weight: .semibold))
            if chevron { Image(systemName: "chevron.down").font(.system(size: 7.5, weight: .bold)) }
        }
        .foregroundStyle(palette.secondary)
        .padding(.horizontal, 7).frame(height: 20)
        .background(Capsule().fill(palette.hover))
    }

    private func sizeField(_ text: Binding<String>, current: Int, commit: @escaping (Int) -> Void) -> some View {
        TextField("", text: text)
            .textFieldStyle(.plain)
            .font(.system(size: 12, weight: .medium).monospacedDigit())
            .multilineTextAlignment(.center)
            .frame(width: 44, height: 22)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(palette.hover))
            .onAppear { text.wrappedValue = "\(current)" }
            .onChange(of: current) { _, v in text.wrappedValue = "\(v)" }
            .onSubmit { if let v = Int(text.wrappedValue.filter(\.isNumber)) { commit(v) } else { text.wrappedValue = "\(current)" } }
    }
}

private struct ToolbarIcon: View {
    let symbol: String
    let help: String
    let palette: ShellPalette
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(selected ? Brand.blue : hovered ? palette.primary : palette.secondary)
                .frame(width: 28, height: 28)
                .background(Circle().fill(selected ? Brand.blue.opacity(0.14) : hovered ? palette.hover : .clear))
                .contentShape(Circle())
        }
        .buttonStyle(PressStyle(scale: 0.9))
        .onHover { hovered = $0 }
        .help(help)
    }
}
