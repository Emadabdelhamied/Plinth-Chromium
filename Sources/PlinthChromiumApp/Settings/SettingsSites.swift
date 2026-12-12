import SwiftUI

/// What sites may do: a default for each permission, and sites that have their own answer. It applies
/// to every space's profile (SiteSettings.swift).
struct SiteSettingsView: View {
    let app: ChromiumApp
    @Environment(\.settingsTheme) private var t
    @State private var selected: SitePermission?
    private var sites: SiteSettingsStore { app.siteSettings }

    var body: some View {
        Group {
            if let selected {
                SitePermissionView(sites: sites, permission: selected) { self.selected = nil }
            } else {
                overview
            }
        }
        .onAppear { sites.load() }
    }

    private var overview: some View {
        SettingsPage(title: "Site Settings", subtitle: "What sites may do, in every space.") {
            SettingsCard {
                ForEach(SitePermission.allCases) { permission in
                    if permission != SitePermission.allCases.first { SettingsDivider() }
                    let count = sites.exceptions(for: permission).count
                    Button { selected = permission } label: {
                        SettingsRow(title: permission.title,
                                    caption: "\(sites.currentDefault(for: permission).displayName) by default"
                                        + (count == 0 ? "" : " · \(count) \(count == 1 ? "site" : "sites")")) {
                            Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold))
                                .foregroundStyle(t.p.tertiary).accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

private struct SitePermissionView: View {
    let sites: SiteSettingsStore
    let permission: SitePermission
    let back: () -> Void
    @Environment(\.settingsTheme) private var t
    @State private var typed = ""
    @State private var decision = SiteDecision.block
    @State private var problem: String?

    var body: some View {
        SettingsPage(title: permission.title, subtitle: permission.caption) {
            SettingsButton(title: "All site settings", systemImage: "chevron.left", action: back)

            SettingsCard(heading: "Default") {
                SettingsRow(title: "Every site", caption: "Sites listed below have their own answer.") {
                    SettingsSegmented(label: "Default for \(permission.title)",
                                      options: permission.defaultChoices.map { ($0, $0.displayName) },
                                      selection: Binding(get: { sites.currentDefault(for: permission) },
                                                         set: { sites.setDefault($0, for: permission) }))
                }
            }

            SettingsCard(heading: "Sites") {
                HStack(spacing: 10) {
                    SettingsTextField(label: "Site address", placeholder: "example.com", text: $typed, width: 220)
                        .onSubmit(add)
                    SettingsSegmented(label: "New site's answer", options: [(SiteDecision.allow, "Allow"), (.block, "Block")],
                                      selection: $decision)
                    SettingsButton(title: "Add", style: .accent, action: add).disabled(typed.isEmpty)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                if let problem { SettingsNote(text: problem, tone: .error) }

                let list = sites.exceptions(for: permission)
                if list.isEmpty {
                    SettingsDivider()
                    SettingsNote(text: "No site has its own answer yet.")
                }
                ForEach(list) { exception in
                    SettingsDivider()
                    row(exception)
                }
            }
        }
    }

    @ViewBuilder private func row(_ exception: SiteException) -> some View {
        SettingsRow(title: exception.label,
                    caption: exception.site == nil
                        ? "\(exception.decision.displayName). A pattern made in Chromium's settings; change it there."
                        : exception.differs ? "Spaces differ. Choosing one applies it to all of them." : nil) {
            if let site = exception.site {
                HStack(spacing: 8) {
                    SettingsSegmented(label: "Answer for \(exception.label)",
                                      options: [(SiteDecision.allow, "Allow"), (.block, "Block")],
                                      selection: Binding(get: { exception.decision },
                                                         set: { sites.setException($0, for: permission, site: site) }))
                    SettingsButton(title: "Remove") { sites.removeException(for: permission, site: site) }
                }
            }
        }
    }

    private func add() {
        guard let site = SiteSettingsRules.origin(from: typed) else {
            problem = "Type a site's address, such as example.com."
            return
        }
        problem = nil
        sites.setException(decision, for: permission, site: site)
        typed = ""
    }
}
