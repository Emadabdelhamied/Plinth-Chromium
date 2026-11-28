import SwiftUI
import PlinthModel

/// Settings ▸ Spaces: the spaces in switcher order, and the profiles behind them.
struct SpacesSettingsView: View {
    let app: ChromiumApp
    @State private var newProfile = ""
    @Environment(\.settingsTheme) private var t

    var body: some View {
        SettingsPage(title: "Spaces", subtitle: "Each space has its own pins, pages, shelf, colour and icon. Switch with ⌃1–⌃9, ⌥⌘← and ⌥⌘→, or a two-finger swipe over the sidebar or dock.") {
            spacesCard
            profilesCard
        }
    }

    private var spacesCard: some View {
        let spaces = app.store.spaces
        return SettingsCard(heading: "Spaces") {
            ForEach(Array(spaces.enumerated()), id: \.element.id) { index, space in
                if index > 0 { SettingsDivider() }
                SettingsRow(title: space.name, caption: caption(space)) {
                    HStack(spacing: 6) {
                        SpaceIcon(space: space, size: 13)
                            .foregroundStyle(space.colours.first.flatMap { SpaceStyle.accent($0, dark: t.isDark) } ?? t.accentText)
                            .frame(width: 24, height: 24)
                        Button { app.store.moveSpace(space.id, toIndex: index - 1) } label: { Image(systemName: "chevron.up") }
                            .disabled(index == 0).accessibilityLabel("Move \(space.name) up")
                        Button { app.store.moveSpace(space.id, toIndex: index + 1) } label: { Image(systemName: "chevron.down") }
                            .disabled(index == spaces.count - 1).accessibilityLabel("Move \(space.name) down")
                        SettingsButton(title: "Edit…") { edit(space.id) }
                        SettingsButton(title: "Delete…") { app.confirmDeleteSpace(space.id) }
                            .disabled(spaces.count < 2)
                    }
                    .controlSize(.small)
                    // A long caption wraps rather than squeezing the buttons.
                    .fixedSize()
                }
            }
            SettingsDivider()
            HStack {
                SettingsButton(title: "New Space…", systemImage: "plus") { edit(nil) }
                Spacer()
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
    }

    private func caption(_ space: Space) -> String {
        var parts = [app.store.profile(space.profile).map { "Profile: \($0.name)" } ?? "Default profile"]
        if !space.linkDomains.isEmpty { parts.append("Opens " + space.linkDomains.joined(separator: ", ")) }
        if !space.linkApps.isEmpty { parts.append("\(space.linkApps.count) app\(space.linkApps.count == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }

    /// The editor opens over a browser window, which comes forward.
    private func edit(_ space: SpaceID?) {
        guard let window = app.keyController(excludingPrivate: true) else { return }
        window.window.makeKeyAndOrderFront(nil)
        if let space { app.editSpace(space, in: window.windowID) } else { app.newSpace(in: window.windowID) }
    }

    private var profilesCard: some View {
        SettingsCard(heading: "Profiles") {
            SettingsNote(text: "A profile has its own cookies, sign-ins, history, saved passwords and extensions. Choose a space's profile when you edit it.")
            SettingsDivider()
            SettingsRow(title: "Default", caption: users(nil)) { EmptyView() }
            ForEach(app.store.profiles) { profile in
                SettingsDivider()
                ProfileRow(app: app, profile: profile, caption: users(profile.id))
            }
            SettingsDivider()
            HStack(spacing: 10) {
                SettingsTextField(label: "New profile name", placeholder: "New profile name", text: $newProfile, width: 220)
                SettingsButton(title: "Add Profile") {
                    app.store.createProfile(name: newProfile)
                    newProfile = ""
                }
                .disabled(newProfile.trimmingCharacters(in: .whitespaces).isEmpty)
                Spacer()
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
    }

    private func users(_ profile: ProfileID?) -> String {
        let names = app.store.spaces.filter { $0.profile == profile }.map(\.name)
        return names.isEmpty ? "Not used by any space." : "Used by " + names.joined(separator: ", ") + "."
    }
}

private struct ProfileRow: View {
    let app: ChromiumApp
    let profile: SpaceProfile
    let caption: String
    @State private var name = ""

    var body: some View {
        let used = app.store.spaces.contains { $0.profile == profile.id }
        SettingsRow(title: profile.name, caption: caption) {
            HStack(spacing: 8) {
                SettingsTextField(label: "Rename \(profile.name)", placeholder: profile.name, text: $name, width: 150)
                SettingsButton(title: "Rename") {
                    app.store.renameProfile(profile.id, to: name)
                    name = ""
                }
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                SettingsButton(title: "Delete…") { app.confirmDeleteProfile(profile.id) }
                    .disabled(used)
                    .help(used ? "A space is using this profile." : "Delete this profile")
            }
        }
    }
}
