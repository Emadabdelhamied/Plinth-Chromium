import SwiftUI
import AppKit
import PlinthSettings

/// The Mac app's protection switches (set as Chromium preferences, see ChromiumPreferences.swift),
/// with a link to Chromium's own controls for the rest. Browsing data is cleared here (BrowsingData.swift).
struct PrivacySettingsView: View {
    let app: ChromiumApp
    @Environment(\.settingsTheme) private var t
    @State private var data = BrowsingData()
    @State private var clearing = false
    @State private var result: String?
    private var settings: SettingsStore { app.settings }

    var body: some View {
        SettingsPage(title: "Privacy & Security") {
            SettingsCard(heading: "Protection") {
                SettingsToggleRow(title: "Block ads and trackers",
                                  caption: "With uBlock Origin Lite, built in. It works on this Mac, from lists that come with Lintel. If a site doesn't work, its button under Extensions lets that site through.",
                                  isOn: Binding(get: { app.prefs.value.blockAds }, set: { app.setBlockAds($0) }))
                if let note = app.blockerNote { SettingsNote(text: note, tone: .plain) }
                SettingsDivider()
                SettingsToggleRow(title: "Block third-party cookies", caption: "Stops sites from following you across other sites. Some embedded logins may need it off.", isOn: settings.binding(\.blockThirdPartyCookies))
                SettingsDivider()
                SettingsToggleRow(title: "Always use HTTPS", caption: "Upgrades http links to https. If a site has no secure version, Lintel asks before opening it unsecured.", isOn: settings.binding(\.httpsOnly))
                SettingsDivider()
                SettingsToggleRow(title: "Send Global Privacy Control", caption: "Tells sites you don't want your data sold or shared.", isOn: settings.binding(\.globalPrivacyControl))
            }

            SettingsCard(heading: "Address bar") {
                SettingsToggleRow(title: "Search suggestions", caption: "Shows suggestions from your search engine as you type in the address bar. This sends what you type to that engine.", isOn: settings.binding(\.searchSuggestionsEnabled))
            }

            SettingsCard(heading: "Clear browsing data") {
                SettingsToggleRow(title: "History", caption: "The pages Lintel remembers for History (⌘Y) and search, cleared now (with iCloud sync on, on your other devices too). Chromium's own list of visits, which colours links and which some extensions can read, is cleared when Lintel next starts.", isOn: $data.history)
                SettingsDivider()
                SettingsRow(title: "History from", caption: "Cookies, site data and the cache are always cleared completely.") {
                    SettingsMenuPicker(label: "History from", options: BrowsingData.Range.allCases.map { ($0, $0.displayName) },
                                       selection: $data.range)
                }
                .disabled(!data.history)
                SettingsDivider()
                SettingsToggleRow(title: "Cookies and site data", caption: "Cookies go now, signing you out of most sites. What sites stored on this Mac goes when Lintel next starts.", isOn: $data.cookies)
                SettingsDivider()
                SettingsToggleRow(title: "Cached images and files", caption: "Pages may load more slowly the next time.", isOn: $data.cache)
                SettingsDivider()
                SettingsNote(text: "Every space. Bookmarks, passwords, open pages, the shelf, Recently Closed, downloads and extensions' settings stay, though an extension that stores data the way sites do may lose it.")
                HStack(spacing: 12) {
                    SettingsButton(title: "Clear Data…", style: .destructive) { confirmClear() }.disabled(data.isEmpty || clearing)
                    if let result {
                        Text(result).font(.system(size: 11.5)).foregroundStyle(t.p.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
            }

            SettingsCard(heading: "Chromium") {
                SettingsRow(title: "Privacy and security", caption: "Safe browsing and the finer cookie controls are in Chromium's own settings.") {
                    SettingsButton(title: "Open…") { app.openFromSettings(URL(string: "chrome://settings/privacy")!) }
                }
            }
        }
    }

    private func confirmClear() {
        let history = data.range == .allTime ? "all history" : "history from the " + data.range.displayName.lowercased()
        let what = [(data.history, history), (data.cookies, "all cookies and site data"), (data.cache, "all cached files")]
            .filter(\.0).map(\.1).formatted(.list(type: .and))
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Clear browsing data?"
        alert.informativeText = "This removes \(what), in every space. This can't be undone."
        let clear = alert.addButton(withTitle: "Clear Data")
        clear.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        guard let window = app.settingsWindow ?? NSApp.keyWindow else { return }
        let data = data
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            clearing = true
            result = "Clearing…"
            Task { @MainActor in
                let report = await app.clearBrowsingData(data)
                clearing = false
                let later = data.history || data.cookies ? " The rest goes when Lintel next starts." : ""
                result = report.failed == 0 ? "Cleared." + later
                    : "Chromium didn't finish for \(report.failed) of \(report.profiles) profiles. Try again."
            }
        }
    }
}
