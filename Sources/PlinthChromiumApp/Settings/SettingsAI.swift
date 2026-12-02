import SwiftUI
import PlinthModel
import PlinthSettings

/// On-device AI, as in the Mac app: the master switch, "By meaning" search and page summaries.
struct AISettingsView: View {
    let app: ChromiumApp
    private var settings: SettingsStore { app.settings }

    var body: some View {
        let enabled = app.ai.isEnabled
        SettingsPage(title: "On-device AI", subtitle: "Everything runs on this Mac. Nothing you browse is sent anywhere.") {
            SettingsCard(heading: "Master switch") {
                SettingsToggleRow(title: "Use on-device AI", caption: availabilityText,
                                  isOn: Binding(get: { app.ai.isEnabled }, set: { app.ai.setEnabled($0) }))
            }
            SettingsCard(heading: "Features") {
                SettingsToggleRow(title: "Search history by meaning", caption: "Find pages by what they were about, not just the words in their title.",
                                  isOn: settings.binding(\.semanticSearchEnabled)).disabled(!enabled)
                SettingsDivider()
                SettingsToggleRow(title: "Page summaries", caption: "Short summaries on the resume card when you come back to a page.",
                                  isOn: settings.binding(\.pageSummariesEnabled)).disabled(!enabled)
                if !enabled { SettingsNote(text: "Turn on on-device AI to use these.") }
            }
        }
        .onAppear { app.ai.refreshAvailability() }
    }

    private var availabilityText: String {
        Self.availabilityText(app.ai.availability, canSearchByMeaning: app.ai.canSearchByMeaning)
    }

    /// The master switch's caption. Without the language model (no Apple Intelligence, as on an Intel
    /// Mac) search by meaning still works, so the caption says which features do.
    static func availabilityText(_ availability: AIAvailability, canSearchByMeaning: Bool) -> String {
        switch availability {
        case .available: "Ready on this Mac."
        case .turnedOff: "Off. Page summaries and meaning search are unavailable."
        case .unavailable(let reason) where canSearchByMeaning:
            "Search by meaning works on this Mac. Ask and page summaries don’t: \(reason)"
        case .unavailable(let reason): "Not available on this Mac right now: \(reason)"
        }
    }
}
