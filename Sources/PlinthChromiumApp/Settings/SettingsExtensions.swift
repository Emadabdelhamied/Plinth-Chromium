import SwiftUI
import AppKit
import PlinthExtensions
import PlinthModel

/// The extensions in the front window's profile: turn them on and off, pin them, open their options,
/// see what they may do and remove them.
struct ExtensionsSettingsView: View {
    let app: ChromiumApp
    @Environment(\.settingsTheme) private var t
    @State private var showingPermissions: Set<String> = []

    /// The window whose profile is shown: the last one used, unless it is private.
    private var window: WindowID? {
        if let id = app.keyWindowID, !app.store.isPrivate(window: id) { return id }
        return app.store.windows.first { !$0.isPrivate && app.controller(for: $0.id) != nil }?.id
    }

    var body: some View {
        let window = window
        let state = window.flatMap { app.extensions.profile(for: $0) }
        let installed = state?.items ?? []
        SettingsPage(title: "Extensions", subtitle: "Lintel runs extensions from the Chrome Web Store.") {
            SettingsCard(heading: installed.isEmpty ? "Installed" : "Installed (\(installed.count))") {
                if installed.isEmpty {
                    SettingsNote(text: window == nil
                        ? "Open a window to see its extensions."
                        : "No extensions yet. Once installed, they appear in the toolbar.")
                } else if let window, let state {
                    ForEach(Array(installed.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { SettingsDivider() }
                        row(item, in: window, state: state)
                    }
                }
            }

            HStack(spacing: 8) {
                SettingsButton(title: "Get Extensions…", systemImage: "plus", style: .accent) { app.menuGetExtensions(nil) }
                SettingsButton(title: "Manage in Chromium…") { app.menuManageExtensions(nil) }
                Spacer(minLength: 0)
            }
            .padding(.leading, 4)
        }
        .onAppear { app.extensions.refresh(window: window) }
    }

    private func row(_ item: InstalledExtension, in window: WindowID, state: ExtensionProfile) -> some View {
        let pinned = state.pins.isPinned(item.id)
        let expanded = showingPermissions.contains(item.id)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                ExtensionIcon(item: item, size: 28)
                    .grayscale(item.isEnabled ? 0 : 1)
                    .opacity(item.isEnabled ? 1 : 0.5)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).font(.system(size: 13, weight: .medium)).foregroundStyle(t.p.primary).lineLimit(1)
                    Text(detail(item)).font(.system(size: 11.5)).foregroundStyle(t.p.secondary)
                    if !item.summary.isEmpty {
                        Text(item.summary).font(.system(size: 11.5)).foregroundStyle(t.p.secondary)
                            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                Toggle("\(item.name) is on", isOn: Binding(get: { item.isEnabled },
                                                          set: { app.extensions.setEnabled(item.id, $0, in: window) }))
                    .labelsHidden().toggleStyle(.switch).tint(t.accent)
                    .disabled(!item.canModify)
            }
            HStack(spacing: 8) {
                if item.isEnabled {
                    SettingsButton(title: pinned ? "Unpin" : "Pin to Toolbar", systemImage: pinned ? "pin.slash" : "pin") {
                        app.extensions.setPinned(item.id, !pinned, in: window)
                    }
                }
                if item.isEnabled, item.optionsURL != nil {
                    SettingsButton(title: "Options") {
                        app.extensions.openOptions(item.id, in: window)
                    }
                }
                SettingsButton(title: expanded ? "Hide Permissions" : "Permissions") {
                    if expanded { showingPermissions.remove(item.id) } else { showingPermissions.insert(item.id) }
                }
                Spacer(minLength: 0)
                if item.canModify {
                    SettingsButton(title: "Remove…") { app.extensions.remove(item.id, in: window) }
                }
            }
            .padding(.leading, 40)
            if expanded {
                VStack(alignment: .leading, spacing: 3) {
                    if item.permissions.isEmpty {
                        Text("No special permissions.")
                    } else {
                        ForEach(item.permissions, id: \.self) { Text("• \($0)").fixedSize(horizontal: false, vertical: true) }
                    }
                }
                .font(.system(size: 11.5)).foregroundStyle(t.p.secondary)
                .padding(.leading, 40)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
    }

    private func detail(_ item: InstalledExtension) -> String {
        var parts = ["Version \(item.version)"]
        if !item.isEnabled { parts.append("Turned off") }
        if item.isUnpacked { parts.append("Loaded from a folder") }
        if !item.canModify { parts.append("Managed by your organisation") }
        return parts.joined(separator: " · ")
    }
}
