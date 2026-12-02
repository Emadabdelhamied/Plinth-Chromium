import Foundation
import Observation

/// The model server as Settings and the rest of the app see it: its saved choices, its API key and
/// its status, observable, around the `LocalModelGenerator` that `AIService` uses.
@MainActor
@Observable
final class LocalModelSetup {
    private(set) var settings: LocalModelSettings
    private(set) var status: LocalModelStatus
    /// The key for the current server's host, from `keys`. Empty when there is none.
    private(set) var apiKey: String
    @ObservationIgnored let generator: LocalModelGenerator
    /// Called after the status changes (the app refreshes the AI's availability and Ask's message).
    @ObservationIgnored var onStatusChange: (() -> Void)?
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private let keys: ModelServerKeyStoring

    init(directory: URL, keys: ModelServerKeyStoring, session: URLSession = .shared) {
        self.directory = directory
        self.keys = keys
        let settings = LocalModelSettings.load(from: directory)
        let key = Self.host(of: settings).flatMap(keys.key(for:)) ?? ""
        self.settings = settings
        self.apiKey = key
        self.generator = LocalModelGenerator(settings: settings, apiKey: key, session: session)
        self.status = generator.status
        generator.setOnChange { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
    }

    func update(_ change: (inout LocalModelSettings) -> Void) {
        var next = settings
        change(&next)
        guard next != settings else { return }
        let newHost = Self.host(of: next) != Self.host(of: settings)
        settings = next
        next.save(to: directory)
        // Each server has its own key.
        if newHost { apiKey = Self.host(of: next).flatMap(keys.key(for:)) ?? "" }
        generator.update(settings: next, apiKey: apiKey)
        refresh()
    }

    /// Saves (or, when empty, removes) the key for the current server.
    func setAPIKey(_ key: String) {
        guard key != apiKey, let host = Self.host(of: settings) else { return }
        apiKey = key
        keys.setKey(key.trimmingCharacters(in: .whitespacesAndNewlines), for: host)
        generator.update(settings: settings, apiKey: key)
        refresh()
    }

    /// Looks for the server again (after starting Ollama, say), in the background.
    func recheck() {
        generator.check()
    }

    /// Looks for the server again and waits until the status is up to date.
    func checkNow() async {
        await generator.checkNow()
        refresh()
    }

    /// The host of a server outside this Mac that the person allowed: where Ask sends page text.
    var outsideHost: String? {
        guard settings.isEnabled, settings.allowsOutside else { return nil }
        return settings.outsideHost
    }

    private static func host(of settings: LocalModelSettings) -> String? {
        settings.serverURL?.host()?.lowercased()
    }

    private func refresh() {
        let now = generator.status
        guard now != status else { return }
        status = now
        onStatusChange?()
    }
}

extension ChromiumApp {
    /// Apple's model can run here, so the model server is never asked.
    var appleModelAvailable: Bool {
        (ai.generator as? PreferredGenerator)?.primary.availability.isAvailable ?? true
    }

    /// The service outside this Mac that Ask sends page text to, when it is the one answering.
    var modelServerOutside: String? {
        appleModelAvailable ? nil : localModel?.outsideHost
    }

    /// Resume card summaries are made without being asked, so they don't go outside this Mac unless
    /// the person allowed that too.
    nonisolated static func summariesMayUseModel(outsideHost: String?, summariesOutside: Bool) -> Bool {
        outsideHost == nil || summariesOutside
    }

    var summariesMayUseModel: Bool {
        Self.summariesMayUseModel(outsideHost: modelServerOutside, summariesOutside: localModel?.settings.summariesOutside ?? false)
    }
}
