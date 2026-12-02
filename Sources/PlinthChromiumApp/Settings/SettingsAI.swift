import SwiftUI
import PlinthAI
import PlinthModel
import PlinthSettings

/// On-device AI, as in the Mac app: the master switch, "By meaning" search and page summaries, and
/// the model server used when this Mac can't run Apple's model.
struct AISettingsView: View {
    let app: ChromiumApp
    private var settings: SettingsStore { app.settings }

    var body: some View {
        let enabled = app.ai.isEnabled
        SettingsPage(title: "On-device AI", subtitle: Self.subtitle(outsideHost: app.modelServerOutside,
                                                                    summariesOutside: app.localModel?.settings.summariesOutside ?? false)) {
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
            if let local = app.localModel {
                ModelServerCard(local: local).disabled(!enabled)
            }
        }
        .onAppear {
            app.ai.refreshAvailability()
            app.localModel?.recheck()
        }
    }

    /// The page's promise, kept true: with a service outside this Mac answering, it says what goes there.
    static func subtitle(outsideHost: String?, summariesOutside: Bool) -> String {
        guard let outsideHost else { return "Everything runs on this Mac. Nothing you browse is sent anywhere." }
        return "Search by meaning runs on this Mac. Ask sends the page’s text and your question to \(outsideHost)."
            + (summariesOutside ? " Page summaries send the page’s text there too." : "")
    }

    private var availabilityText: String {
        Self.availabilityText(app.ai.availability, canSearchByMeaning: app.ai.canSearchByMeaning,
                              serverModel: serverModelInUse, outsideHost: app.modelServerOutside)
    }

    /// The model server's model when it is the one answering (Apple's can't run here).
    private var serverModelInUse: String? {
        guard case .ready(let model, _) = app.localModel?.status, !app.appleModelAvailable else { return nil }
        return model
    }

    /// The master switch's caption. Without the language model (no Apple Intelligence, as on an Intel
    /// Mac) search by meaning still works, so the caption says which features do.
    static func availabilityText(_ availability: AIAvailability, canSearchByMeaning: Bool,
                                 serverModel: String? = nil, outsideHost: String? = nil) -> String {
        switch availability {
        case .available:
            if let serverModel, let outsideHost { "Ready, with \(serverModel) at \(outsideHost)." }
            else if let serverModel { "Ready on this Mac, with the local model \(serverModel)." }
            else { "Ready on this Mac." }
        case .turnedOff: "Off. Page summaries and meaning search are unavailable."
        case .unavailable(let reason) where canSearchByMeaning:
            "Search by meaning works on this Mac. Ask and page summaries don’t: \(reason)"
        case .unavailable(let reason): "Not available on this Mac right now: \(reason)"
        }
    }
}

/// The model server: on or off, its address and model, whether a server outside this Mac may be
/// used (with its key, and whether summaries may go there), and whether it is answering.
private struct ModelServerCard: View {
    let local: LocalModelSetup

    var body: some View {
        let on = local.settings.isEnabled
        let outsideHost = local.settings.outsideHost
        SettingsCard(heading: "Model server") {
            SettingsToggleRow(title: "Use a model server",
                              caption: "When this Mac can’t run Apple’s model, Ask and page summaries use a model server instead: Ollama, llama.cpp’s server or LM Studio on this Mac, or an online service if you allow it below.",
                              isOn: Binding(get: { local.settings.isEnabled }, set: { value in local.update { $0.isEnabled = value } }))
            SettingsDivider()
            SettingsRow(title: "Server", caption: "On this Mac: Ollama localhost:11434/v1 · llama.cpp localhost:8080/v1 · LM Studio localhost:1234/v1") {
                SettingsTextField(label: "Model server address", placeholder: LocalModelSettings.defaultServer,
                                  text: Binding(get: { local.settings.server }, set: { value in local.update { $0.server = value } }), width: 240)
            }
            .disabled(!on)
            SettingsDivider()
            SettingsRow(title: "Model", caption: outsideHost == nil ? "Leave empty to use the first model the server has."
                                                                    : "The model’s name, as the service gives it.") {
                SettingsTextField(label: "Model name", placeholder: LocalModelSettings.suggestedModel,
                                  text: Binding(get: { local.settings.model }, set: { value in local.update { $0.model = value } }), width: 240)
            }
            .disabled(!on)
            SettingsDivider()
            SettingsToggleRow(title: "Allow a server outside this Mac",
                              caption: "Ask then sends the page’s text and your question to that service, over https. Search by meaning stays on this Mac.",
                              isOn: Binding(get: { local.settings.allowsOutside }, set: { value in local.update { $0.allowsOutside = value } }))
                .disabled(!on)
            if local.settings.allowsOutside {
                SettingsDivider()
                SettingsRow(title: "API key", caption: "Kept in your Mac’s Keychain and sent only to \(outsideHost ?? "this server").") {
                    SettingsTextField(label: "API key", placeholder: "Paste the service’s key",
                                      text: Binding(get: { local.apiKey }, set: { local.setAPIKey($0) }), width: 240, secure: true)
                }
                .disabled(!on || local.settings.serverURL == nil)
                SettingsDivider()
                SettingsToggleRow(title: "Send pages for summaries too",
                                  caption: "Summaries are made on their own when a site comes back from the shelf, so its text would be sent without you asking. Off, the card only marks where you left off.",
                                  isOn: Binding(get: { local.settings.summariesOutside }, set: { value in local.update { $0.summariesOutside = value } }))
                    .disabled(!on)
            }
            SettingsDivider()
            SettingsRow(title: "Status", caption: nil) {
                SettingsButton(title: "Check Again", systemImage: "arrow.clockwise") { local.recheck() }
            }
            .disabled(!on)
            SettingsNote(text: local.status.settingsText, tone: local.status.isReady ? .good : (on ? .warning : .plain))
        }
    }
}
