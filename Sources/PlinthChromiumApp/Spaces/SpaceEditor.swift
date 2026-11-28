import AppKit
import SwiftUI
import UniformTypeIdentifiers
import PlinthModel
import PlinthPanels

/// The card that makes or edits a space: name, icon, colour, profile and the links that open in it.
struct SpaceEditor: View {
    let app: ChromiumApp
    let window: WindowID
    let onClose: () -> Void
    @State private var draft: SpaceDraft
    @State private var showsEmoji: Bool
    @FocusState private var nameFocused: Bool
    @Environment(\.colorScheme) private var scheme

    static let width: CGFloat = 440

    init(app: ChromiumApp, window: WindowID, space: SpaceID?, onClose: @escaping () -> Void) {
        self.app = app; self.window = window; self.onClose = onClose
        let draft = app.store.space(space).map(SpaceDraft.init) ?? SpaceDraft.fresh(among: app.store.spaces)
        _draft = State(initialValue: draft)
        _showsEmoji = State(initialValue: !draft.icon.allSatisfy(\.isASCII))
    }

    private var accent: Color {
        draft.colours.first.flatMap { SpaceStyle.accent($0, dark: scheme == .dark) } ?? app.accent(scheme)
    }

    var body: some View {
        let p = PanelPalette(scheme)
        VStack(spacing: 0) {
            header(p)
            Rectangle().fill(p.divider).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    iconPicker(p)
                    colourPicker(p)
                    profilePicker(p)
                    links(p)
                }
                .padding(16)
            }
            .frame(maxHeight: 430)
            Rectangle().fill(p.divider).frame(height: 1)
            footer(p)
        }
        .frame(width: Self.width)
        .panelChrome()
        .onAppear { nameFocused = true }
        .onExitCommand(perform: onClose)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(draft.id == nil ? "New space" : "Edit space")
    }

    private func header(_ p: PanelPalette) -> some View {
        let preview = Space(name: draft.name, icon: draft.icon, colours: draft.colours)
        return HStack(spacing: 12) {
            SpaceIcon(space: preview, size: 18)
                .foregroundStyle(accent)
                .frame(width: 40, height: 40)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(accent.opacity(0.18)))
            TextField("Space name", text: $draft.name)
                .textFieldStyle(.plain)
                .font(Brand.display(20, weight: .bold))
                .foregroundStyle(p.primary)
                .focused($nameFocused)
                .onSubmit(save)
        }
        .padding(16)
    }

    private func label(_ text: String, _ p: PanelPalette) -> some View {
        Text(text.uppercased()).font(Brand.display(11, weight: .bold)).tracking(0.8).foregroundStyle(p.tertiary)
            .accessibilityAddTraits(.isHeader)
    }

    private func iconPicker(_ p: PanelPalette) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                label("Icon", p)
                Spacer()
                Picker("Icon kind", selection: $showsEmoji) {
                    Text("Symbols").tag(false)
                    Text("Emoji").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 12), spacing: 4) {
                ForEach(showsEmoji ? SpaceStyle.emoji : SpaceStyle.symbols, id: \.self) { icon in
                    let selected = draft.icon == icon
                    Button { draft.icon = icon } label: {
                        SpaceIcon(space: Space(name: "", icon: icon), size: showsEmoji ? 15 : 12)
                            .foregroundStyle(selected ? accent : p.secondary)
                            .frame(width: 28, height: 28)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(selected ? accent.opacity(0.18) : .clear))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(selected ? accent : .clear, lineWidth: 1.5))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(icon)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }

    private func colourPicker(_ p: PanelPalette) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            label("Colour", p)
            swatchRow(selected: draft.colours.first, none: "App colour", p) { hex in
                if let hex {
                    draft.colours = [hex] + draft.colours.dropFirst().filter { $0 != hex }
                } else {
                    draft.colours = []
                }
            }
            if !draft.colours.isEmpty {
                Text("Blend with").font(.system(size: 11.5)).foregroundStyle(p.secondary)
                swatchRow(selected: draft.colours.count > 1 ? draft.colours[1] : nil, none: "No blend", p) { hex in
                    draft.colours = Array(draft.colours.prefix(1)) + (hex.map { [$0] } ?? [])
                }
            }
        }
    }

    private func swatchRow(selected: String?, none: String, _ p: PanelPalette, pick: @escaping (String?) -> Void) -> some View {
        // A colour from an import may not be one of the swatches; it is offered too.
        var swatches = SpaceStyle.swatches
        if let selected, !swatches.contains(where: { $0.hex == selected }) { swatches.insert(("Current colour", selected), at: 0) }
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 14), spacing: 4) {
            Button { pick(nil) } label: {
                Image(systemName: "slash.circle").font(.system(size: 17)).foregroundStyle(selected == nil ? p.primary : p.tertiary)
                    .frame(width: 24, height: 24).contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(none)
            .accessibilityLabel(none)
            .accessibilityAddTraits(selected == nil ? .isSelected : [])
            ForEach(swatches, id: \.hex) { swatch in
                Button { pick(swatch.hex) } label: {
                    Circle().fill(SpaceStyle.color(swatch.hex) ?? .gray)
                        .frame(width: 18, height: 18)
                        .padding(3)
                        .overlay(Circle().strokeBorder(selected == swatch.hex ? p.primary : .clear, lineWidth: 2))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(swatch.name)
                .accessibilityLabel(swatch.name)
                .accessibilityAddTraits(selected == swatch.hex ? .isSelected : [])
            }
        }
    }

    private func profilePicker(_ p: PanelPalette) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            label("Profile", p)
            Picker("Profile", selection: $draft.profile) {
                Text("Default").tag(SpaceDraft.ProfileChoice.standard)
                ForEach(app.store.profiles) { profile in
                    Text(profile.name).tag(SpaceDraft.ProfileChoice.existing(profile.id))
                }
                Divider()
                Text("New profile").tag(SpaceDraft.ProfileChoice.new)
            }
            .labelsHidden().fixedSize()
            if draft.profile == .new {
                TextField(draft.name.isEmpty ? "Profile name" : draft.name, text: $draft.newProfileName)
                    .textFieldStyle(.roundedBorder)
            }
            Text(profileNote).font(.system(size: 11.5)).foregroundStyle(p.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var profileNote: String {
        let changed = draft.id.flatMap { app.store.space($0) }.map { SpaceDraft($0).profile != draft.profile } ?? false
        if changed { return "This space's pages will reload with the other profile's cookies and sign-ins." }
        return "A profile has its own cookies, sign-ins, history, saved passwords and extensions. Spaces can share one."
    }

    private func links(_ p: PanelPalette) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            label("Opens here", p)
            TextField("Websites, e.g. github.com, linear.app", text: $draft.domains)
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
            ForEach(draft.apps, id: \.self) { app in
                HStack(spacing: 8) {
                    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 18, height: 18)
                        Text(FileManager.default.displayName(atPath: url.path)).font(.system(size: 12.5)).foregroundStyle(p.primary)
                    } else {
                        Image(systemName: "app").frame(width: 18, height: 18)
                        Text(app).font(.system(size: 12.5)).foregroundStyle(p.primary)
                    }
                    Spacer()
                    Button { draft.apps.removeAll { $0 == app } } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(p.tertiary)
                        .accessibilityLabel("Remove")
                }
            }
            Button("Add an App…", action: chooseApp).controlSize(.small)
            Text("Links from these apps, and to these websites from other apps or a new page, open in this space.")
                .font(.system(size: 11.5)).foregroundStyle(p.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.message = "Links from these apps will open in this space."
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let id = Bundle(url: url)?.bundleIdentifier, !draft.apps.contains(id) { draft.apps.append(id) }
        }
    }

    private func footer(_ p: PanelPalette) -> some View {
        HStack(spacing: 10) {
            if let id = draft.id, app.store.spaces.count > 1 {
                Button("Delete Space…", role: .destructive) { app.confirmDeleteSpace(id) }
                    .buttonStyle(.plain).font(.system(size: 12.5, weight: .medium)).foregroundStyle(p.secondary)
            }
            Spacer()
            Button("Cancel", action: onClose).keyboardShortcut(.cancelAction)
            Button(draft.id == nil ? "Create Space" : "Save", action: save)
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .tint(accent)
                .disabled(!draft.canSave)
        }
        .padding(14)
    }

    private func save() { app.saveSpace(draft, in: window) }
}
