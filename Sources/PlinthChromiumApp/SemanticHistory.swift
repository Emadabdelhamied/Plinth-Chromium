import Foundation
import PlinthAI
import PlinthModel
import PlinthSettings
import PlinthStore

// Semantic history: pages read for a while are embedded on this Mac, and the command bar and the
// shelf list "By meaning" matches after their keyword results. As in the Mac app (AppFeatures.swift).

/// When a page's latest visit goes to the semantic index. Pure, so the rules can be tested.
enum SemanticIndexing {
    /// The visit qualifies (`SemanticIndex.shouldIndex`: 30 s read, http or https), "By meaning" is
    /// on in Settings, the AI is on and can embed text (`AIService.canSearchByMeaning`), the page is
    /// not in a private window, and this visit hasn't been sent already this run.
    static func shouldIndex(_ entry: HistoryEntry?, semanticSearchEnabled: Bool, canEmbed: Bool,
                            isPrivate: Bool, alreadyIndexed: Set<UUID>) -> Bool {
        guard let entry, semanticSearchEnabled, canEmbed, !isPrivate else { return false }
        return SemanticIndex.shouldIndex(entry) && !alreadyIndexed.contains(entry.id)
    }

    /// Queries shorter than this get no by-meaning results (as on the Mac).
    static let minimumQueryLength = 3
}

extension ChromiumApp {
    /// Sets up on-device AI in this app's storage folder, as `AppController` does, with a local model
    /// server for Ask and summaries when this Mac can't run Apple's model (Intel Macs). PLINTH_AI=fake
    /// uses the package's fakes.
    func setUpAI() {
        if ProcessInfo.processInfo.environment["PLINTH_AI"]?.lowercased() == "fake" {
            ai = AIService.makeDefault(storageDirectory: storageDirectory)
        } else {
            // Scratch profiles keep API keys in memory, away from the Keychain (as passwords do).
            let keys: ModelServerKeyStoring = isScratchProfile ? InMemoryModelServerKeys() : KeychainModelServerKeys()
            let local = LocalModelSetup(directory: storageDirectory, keys: keys)
            local.onStatusChange = { [weak self] in self?.localModelChanged() }
            localModel = local
            ai = AIService(storageDirectory: storageDirectory,
                           generator: PreferredGenerator(primary: FoundationModelsGenerator(), fallback: local.generator),
                           embedder: NaturalLanguageEmbedder())
        }
        applyAISettings(settings.value)
    }

    /// The local model came or went: the AI's availability, and Ask's message where it shows one.
    func localModelChanged() {
        ai.refreshAvailability()
        for controller in allControllers where controller.chrome.askMessage != nil && !controller.chrome.askStreaming {
            controller.chrome.askMessage = BrowserWindowController.askMessage(for: ai.availability)
        }
    }

    func applyAISettings(_ value: AppSettings) {
        ai.semanticEnabled = value.semanticSearchEnabled
        ai.summariesEnabled = value.pageSummariesEnabled
    }

    /// A page in a private window (or one Plinth can't place) is never read for the index.
    func isPrivatePage(_ page: PageID) -> Bool {
        guard let window = store.windowID(containing: page) else {
            // Pins live outside windows and are never private; anything else unplaced is treated as private.
            return !store.pins.contains { $0.page.id == page }
        }
        return store.isPrivate(window: window)
    }

    /// Pages read for 30 s or more are embedded once, locally. Called on every dwell tick.
    func indexForMeaningIfNeeded(_ page: PageID) {
        let entry = store.latestHistoryEntry(for: page)
        guard SemanticIndexing.shouldIndex(entry, semanticSearchEnabled: settings.value.semanticSearchEnabled,
                                           canEmbed: ai.canSearchByMeaning, isPrivate: isPrivatePage(page),
                                           alreadyIndexed: indexedHistory), let entry else { return }
        indexedHistory.insert(entry.id)
        Task { @MainActor [weak self] in
            guard let self, let text = await self.pool.readableText(for: page), text.url == entry.url else {
                self?.indexedHistory.remove(entry.id)
                return
            }
            await self.ai.indexIfNeeded(entry: entry, text: text)
        }
    }

    /// "By meaning" results for the command bar and the shelf, after the keyword results. With
    /// spaces, only pages from the history of `window`'s profile.
    func semanticResults(for query: String, in window: WindowID? = nil) async -> [SearchResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard settings.value.semanticSearchEnabled, trimmed.count >= SemanticIndexing.minimumQueryLength,
              ai.canSearchByMeaning else { return [] }
        var matches = await ai.semanticSearch(trimmed, limit: 8)
        if let window, !store.profiles.isEmpty {
            let here = Set(store.history(profile: store.activeSpace(in: window)?.profile).map(\.url))
            matches = matches.filter { here.contains($0.url) }
        }
        let found = store.semanticResults(matches, excluding: store.search(trimmed, limit: 16), limit: 4)
        return window.map { store.namingSpaces(found, from: $0) } ?? found
    }

    /// Writes the semantic index before quitting (waits at most a second).
    func flushAI() {
        guard let ai else { return }
        let done = DispatchSemaphore(value: 0)
        Task.detached { await ai.flush(); done.signal() }
        _ = done.wait(timeout: .now() + 1)
    }

    @objc func menuToggleAI(_ sender: Any?) {
        ai.setEnabled(!ai.isEnabled)
        ai.refreshAvailability()
    }
}

extension AIService {
    /// "By meaning" needs the master switch and the sentence embedder (NaturalLanguage), not the
    /// language model, so it works on Macs that can't run Apple Intelligence, Intel ones included.
    /// Ask and page summaries still go by `availability`, which is the language model's.
    var canSearchByMeaning: Bool { isEnabled && embedder.isAvailable }
}
