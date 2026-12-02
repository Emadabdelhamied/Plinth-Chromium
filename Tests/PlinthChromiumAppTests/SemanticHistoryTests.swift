import Foundation
import Testing
import PlinthAI
import PlinthModel
import PlinthReader
@testable import PlinthChromiumApp

@Suite struct SemanticIndexingTests {
    func entry(_ url: String = "https://example.com/article", dwell: TimeInterval = 40) -> HistoryEntry {
        HistoryEntry(url: URL(string: url)!, title: "An article", name: "Article", key: SiteKey("example.com"),
                     visitedAt: Date(), dwell: dwell)
    }

    func decide(_ e: HistoryEntry?, enabled: Bool = true, available: Bool = true, isPrivate: Bool = false,
                indexed: Set<UUID> = []) -> Bool {
        SemanticIndexing.shouldIndex(e, semanticSearchEnabled: enabled, canEmbed: available,
                                     isPrivate: isPrivate, alreadyIndexed: indexed)
    }

    @Test func aPageReadForHalfAMinuteIsIndexed() {
        #expect(decide(entry()))
    }

    @Test func aShortVisitIsNot() {
        #expect(!decide(entry(dwell: 10)))
        #expect(decide(entry(dwell: 30)))
    }

    @Test func onlyWebPagesAreIndexed() {
        #expect(!decide(entry("file:///Users/me/notes.html")))
        #expect(!decide(entry("chrome://extensions")))
        #expect(decide(entry("http://example.com")))
    }

    @Test func privatePagesAreNeverIndexed() {
        #expect(!decide(entry(), isPrivate: true))
    }

    @Test func settingsAndAvailabilityAreHonoured() {
        #expect(!decide(entry(), enabled: false))
        #expect(!decide(entry(), available: false))
        #expect(!decide(nil))
    }

    @Test func aVisitIsSentOnlyOnce() {
        let e = entry()
        #expect(!decide(e, indexed: [e.id]))
        #expect(decide(e, indexed: [UUID()]))
    }
}

/// Search by meaning on a Mac without Apple's language model (an Intel Mac, or Apple Intelligence off):
/// it needs only the switch and the embedder.
@MainActor @Suite struct MeaningWithoutTheModelTests {
    static let noModel = AIAvailability.unavailable(reason: "This Mac can’t run Apple Intelligence.")

    func service(model: AIAvailability = noModel, embedder: Bool = true) -> AIService {
        let dir = FileManager.default.temporaryDirectory.appending(path: "plinth-meaning-\(UUID().uuidString)")
        return AIService(storageDirectory: dir, generator: FakeTextGenerator(availability: model),
                         embedder: FakeEmbedder(isAvailable: embedder))
    }

    @Test func itNeedsTheEmbedderNotTheModel() {
        #expect(service().canSearchByMeaning)
        #expect(service(model: .available).canSearchByMeaning)
        #expect(!service(embedder: false).canSearchByMeaning)
    }

    @Test func theMasterSwitchStillTurnsItOff() {
        let ai = service()
        ai.setEnabled(false)
        #expect(!ai.canSearchByMeaning)
        ai.setEnabled(true)
        #expect(ai.canSearchByMeaning)
    }

    @Test func aPageReadWithoutTheModelIsFoundByMeaning() async {
        let ai = service()
        #expect(!ai.availability.isAvailable)
        let url = URL(string: "https://example.com/sourdough")!
        let read = HistoryEntry(url: url, title: "Sourdough at home", name: "Sourdough", key: SiteKey("example.com"),
                                visitedAt: Date(), dwell: 45)
        await ai.indexIfNeeded(entry: read, text: PageText(url: url, title: read.title,
                                                          text: "Baking sourdough bread at home with a starter.",
                                                          extractedAt: Date()))
        let matches = await ai.semanticSearch("sourdough bread starter", limit: 5)
        #expect(matches.map(\.url) == [url])
    }

    @Test func settingsSayWhatStillWorks() {
        let reason = "This Mac can’t run Apple Intelligence."
        let partial = AISettingsView.availabilityText(.unavailable(reason: reason), canSearchByMeaning: true)
        #expect(partial.hasPrefix("Search by meaning works on this Mac."))
        #expect(partial.hasSuffix(reason))
        #expect(AISettingsView.availabilityText(.unavailable(reason: reason), canSearchByMeaning: false)
                == "Not available on this Mac right now: \(reason)")
        #expect(AISettingsView.availabilityText(.available, canSearchByMeaning: true) == "Ready on this Mac.")
        #expect(AISettingsView.availabilityText(.available, canSearchByMeaning: true, serverModel: "qwen2.5:1.5b")
                == "Ready on this Mac, with the local model qwen2.5:1.5b.")
        #expect(AISettingsView.availabilityText(.available, canSearchByMeaning: true, serverModel: "llama-3.1-8b", outsideHost: "api.groq.com")
                == "Ready, with llama-3.1-8b at api.groq.com.")
        #expect(AISettingsView.availabilityText(.turnedOff, canSearchByMeaning: false).hasPrefix("Off."))
    }
}

@Suite struct PageTextScriptTests {
    @Test func theReaderScriptIsCalledWithItsArguments() {
        let script = PageTextScript.expression(limit: 500)
        #expect(script.hasPrefix("(function (limit, focusLength) {"))
        #expect(script.hasSuffix("})(500, \(ReaderScript.focusExcerptLength))"))
        #expect(script.contains(ReaderScript.source))
        #expect(PageTextScript.expression(limit: -3).hasSuffix("})(0, \(ReaderScript.focusExcerptLength))"))
    }

    @Test func plainTextIsTidiedAndCapped() {
        let url = URL(string: "https://example.com")!
        let text = PageTextScript.plainText("  Hello   there \n\n\n  second\tline  \n", pageURL: url, title: "T", limit: 100)
        #expect(text?.text == "Hello there\nsecond line")
        #expect(text?.title == "T")
        #expect(text?.focusExcerpt == nil)
        #expect(PageTextScript.plainText("abcdef", pageURL: url, title: "", limit: 3)?.text == "abc")
        #expect(PageTextScript.plainText(" \n \n", pageURL: url, title: "", limit: 100) == nil)
        #expect(PageTextScript.plainText(nil, pageURL: url, title: "", limit: 100) == nil)
    }
}
