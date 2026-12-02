import Foundation
import Synchronization
import Testing
import PlinthAI
import PlinthModel
@testable import PlinthChromiumApp

@Suite struct OpenAIChatTests {
    @Test func theServerAddressGetsItsAPIPath() {
        #expect(OpenAIChat.serverURL("http://localhost:11434")?.absoluteString == "http://localhost:11434/v1")
        #expect(OpenAIChat.serverURL(" http://localhost:8080/v1 ")?.absoluteString == "http://localhost:8080/v1")
        #expect(OpenAIChat.serverURL("http://127.0.0.1:1234/")?.absoluteString == "http://127.0.0.1:1234/v1")
        #expect(OpenAIChat.serverURL("localhost:11434") == nil)
        #expect(OpenAIChat.serverURL("ftp://localhost/v1") == nil)
        #expect(OpenAIChat.serverURL("") == nil)
    }

    @Test func onlyThisMacsServersAreUsed() {
        for local in ["http://localhost:11434/v1", "http://127.0.0.1:8080/v1", "http://[::1]:1234/v1", "http://ollama.localhost/v1"] {
            #expect(OpenAIChat.isOnThisMac(URL(string: local)!), "\(local)")
        }
        for remote in ["http://example.com/v1", "http://192.168.1.5:11434/v1", "http://localhost.example.com/v1", "https://api.openai.com/v1"] {
            #expect(!OpenAIChat.isOnThisMac(URL(string: remote)!), "\(remote)")
        }
        #expect(OpenAIChat.shortAddress(URL(string: "http://localhost:11434/v1")!) == "localhost:11434")
    }

    @Test func theModelIsTheChosenOneOrTheFirst() {
        let offered = ["qwen2.5:1.5b", "llama3.2:latest"]
        #expect(OpenAIChat.chooseModel(preferred: "", offered: offered) == "qwen2.5:1.5b")
        #expect(OpenAIChat.chooseModel(preferred: "llama3.2:latest", offered: offered) == "llama3.2:latest")
        #expect(OpenAIChat.chooseModel(preferred: "Llama3.2", offered: offered) == "llama3.2:latest")
        #expect(OpenAIChat.chooseModel(preferred: "gemma3", offered: offered) == nil)
        #expect(OpenAIChat.chooseModel(preferred: "", offered: []) == nil)
        let list = Data(#"{"object":"list","data":[{"id":"a","object":"model"},{"id":"b"}]}"#.utf8)
        #expect(OpenAIChat.modelIDs(fromModelsResponse: list) == ["a", "b"])
        #expect(OpenAIChat.modelIDs(fromModelsResponse: Data("<html>".utf8)) == nil)
    }

    @Test func theRequestCarriesTheInstructionsAndThePrompt() throws {
        let body = OpenAIChat.chatBody(model: "m", instructions: "Be brief.", prompt: "Question?", stream: true)
        let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(object["model"] as? String == "m")
        #expect(object["stream"] as? Bool == true)
        let messages = try #require(object["messages"] as? [[String: String]])
        #expect(messages == [["role": "system", "content": "Be brief."], ["role": "user", "content": "Question?"]])
    }

    @Test func streamedLinesAreRead() {
        #expect(OpenAIChat.event(fromLine: #"data: {"choices":[{"index":0,"delta":{"content":"Hel"}}]}"#) == .text("Hel"))
        #expect(OpenAIChat.event(fromLine: #"data: {"choices":[{"index":0,"delta":{"role":"assistant","content":""}}]}"#) == .skip)
        #expect(OpenAIChat.event(fromLine: "data: [DONE]") == .done)
        #expect(OpenAIChat.event(fromLine: #"data: {"error":{"message":"model is loading"}}"#) == .error("model is loading"))
        #expect(OpenAIChat.event(fromLine: ": keep-alive") == .skip)
        #expect(OpenAIChat.event(fromLine: "data: not json") == .skip)
    }

    @Test func aWholeAnswerAndServerErrorsAreRead() {
        #expect(OpenAIChat.messageContent(fromResponse: Data(#"{"choices":[{"message":{"role":"assistant","content":"Hi."}}]}"#.utf8)) == "Hi.")
        #expect(OpenAIChat.errorMessage(fromResponse: Data(#"{"error":{"message":"model \"x\" not found"}}"#.utf8)) == "model \"x\" not found")
        #expect(OpenAIChat.errorMessage(fromResponse: Data(#"{"error":"bad request"}"#.utf8)) == "bad request")
        #expect(OpenAIChat.errorMessage(fromResponse: Data("{}".utf8)) == nil)
    }

    @Test func aReasoningModelsThinkingIsLeftOut() {
        #expect(OpenAIChat.visibleAnswer("<think>Let me see.</think>\n\nIt says yes.") == "It says yes.")
        #expect(OpenAIChat.visibleAnswer("<think>Still thinking") == "")
        #expect(OpenAIChat.visibleAnswer("  Plain answer. ") == "Plain answer.")
    }
}

@Suite struct LocalModelStatusTests {
    @Test func onlyAReadyModelIsAvailable() {
        #expect(LocalModelStatus.ready(model: "m", address: "localhost:11434").availability == .available)
        #expect(!LocalModelStatus.checking.availability.isAvailable)
        #expect(!LocalModelStatus.off.availability.isAvailable)
    }

    @Test func theMessagesSayWhatToDo() {
        let none = LocalModelStatus.noServer(address: "localhost:11434")
        #expect(none.askReason.contains("ollama pull \(LocalModelSettings.suggestedModel)"))
        #expect(none.askReason.contains("localhost:11434"))
        #expect(LocalModelStatus.missingModel("gemma3", address: "localhost:11434").askReason.contains("ollama pull gemma3"))
        #expect(LocalModelStatus.ready(model: "m", address: "localhost:11434").settingsText == "Ready: m at localhost:11434.")
    }

    @Test func settingsAreSavedAndTheEnvironmentWins() {
        let dir = FileManager.default.temporaryDirectory.appending(path: "plinth-local-\(UUID().uuidString)")
        #expect(LocalModelSettings.load(from: dir, environment: [:]) == LocalModelSettings())
        LocalModelSettings(isEnabled: false, server: "http://localhost:8080/v1", model: "x").save(to: dir)
        #expect(LocalModelSettings.load(from: dir, environment: [:]) == LocalModelSettings(isEnabled: false, server: "http://localhost:8080/v1", model: "x"))
        let overridden = LocalModelSettings.load(from: dir, environment: ["PLINTH_LOCAL_MODEL_URL": "http://localhost:1234/v1", "PLINTH_LOCAL_MODEL": "y"])
        #expect(overridden.server == "http://localhost:1234/v1" && overridden.model == "y" && !overridden.isEnabled)
    }

    @Test func aFileFromBeforeTheOutsideOptionKeepsItsChoices() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "plinth-local-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(#"{"isEnabled":true,"server":"http://localhost:8080/v1","model":"x"}"#.utf8)
            .write(to: dir.appending(path: LocalModelSettings.fileName))
        let loaded = LocalModelSettings.load(from: dir, environment: [:])
        #expect(loaded.server == "http://localhost:8080/v1" && loaded.model == "x")
        #expect(!loaded.allowsOutside && !loaded.summariesOutside)
    }

    @Test func onlyAServerElsewhereHasAnOutsideHost() {
        #expect(LocalModelSettings(server: "https://api.groq.com/openai/v1").outsideHost == "api.groq.com")
        #expect(LocalModelSettings(server: "http://localhost:11434/v1").outsideHost == nil)
        #expect(LocalModelSettings(server: "not an address").outsideHost == nil)
    }

    @Test func summariesStayOnThisMacUnlessAllowed() {
        #expect(ChromiumApp.summariesMayUseModel(outsideHost: nil, summariesOutside: false))
        #expect(!ChromiumApp.summariesMayUseModel(outsideHost: "api.groq.com", summariesOutside: false))
        #expect(ChromiumApp.summariesMayUseModel(outsideHost: "api.groq.com", summariesOutside: true))
    }

    @Test func theSettingsPageSaysWhereTextGoes() {
        #expect(AISettingsView.subtitle(outsideHost: nil, summariesOutside: false)
                == "Everything runs on this Mac. Nothing you browse is sent anywhere.")
        let ask = AISettingsView.subtitle(outsideHost: "api.groq.com", summariesOutside: false)
        #expect(ask == "Search by meaning runs on this Mac. Ask sends the page’s text and your question to api.groq.com.")
        #expect(AISettingsView.subtitle(outsideHost: "api.groq.com", summariesOutside: true).hasSuffix("Page summaries send the page’s text there too."))
    }
}

/// A model server outside this Mac, against the stand-in server: nothing is sent until it is
/// allowed, over https, with a key; then the key goes with every request.
@Suite struct OutsideServerTests {
    func outside(port: Int, scheme: String = "https", model: String = "m", allowed: Bool = true) -> LocalModelSettings {
        LocalModelSettings(isEnabled: true, server: "\(scheme)://api.example.test:\(port)/v1", model: model, allowsOutside: allowed)
    }

    /// The Authorization header of each request the stand-in server got.
    final class Seen: Sendable {
        private let headers = Mutex<[String]>([])
        func add(_ header: String) { headers.withLock { $0.append(header) } }
        func withLock<T>(_ body: ([String]) -> T) -> T { headers.withLock { body($0) } }
    }

    /// Serves `port`, recording the Authorization headers.
    func serve(_ port: Int, modelsStatus: Int = 200) -> Seen {
        let seen = Seen()
        StubServer.serve(port: port) { request, _ in
            seen.add(request.value(forHTTPHeaderField: "Authorization") ?? "none")
            if request.url?.path() == "/v1/models" {
                return modelsStatus == 200 ? (200, LocalModelServerTests.models)
                                           : (modelsStatus, Data(#"{"error":{"message":"Invalid API Key"}}"#.utf8))
            }
            return (200, LocalModelServerTests.sse(["From ", "the service."]))
        }
        return seen
    }

    @Test func nothingIsSentOutsideUntilAllConditionsHold() async {
        let port = StubServer.newPort()
        let seen = serve(port)
        let address = "api.example.test:\(port)"
        #expect(await LocalModelGenerator.probe(outside(port: port, allowed: false), apiKey: "k", session: StubServer.session)
                == .outsideNotAllowed(address: address))
        #expect(await LocalModelGenerator.probe(outside(port: port, scheme: "http"), apiKey: "k", session: StubServer.session)
                == .needsHTTPS(address: address))
        #expect(await LocalModelGenerator.probe(outside(port: port), apiKey: nil, session: StubServer.session)
                == .needsKey(address: address))
        #expect(await LocalModelGenerator.probe(outside(port: port), apiKey: "  ", session: StubServer.session)
                == .needsKey(address: address))
        #expect(seen.withLock { $0.isEmpty })
    }

    @Test func theKeyGoesWithEveryRequest() async throws {
        let port = StubServer.newPort()
        let seen = serve(port)
        let generator = LocalModelGenerator(settings: outside(port: port, model: "llama-3.1-8b"), apiKey: "secret", session: StubServer.session)
        for _ in 0..<100 where generator.status == .checking { try await Task.sleep(for: .milliseconds(20)) }
        #expect(generator.status == .ready(model: "llama-3.1-8b", address: "api.example.test:\(port)"))
        var answer = ""
        for try await partial in generator.stream(prompt: "p", instructions: "i") { answer = partial }
        #expect(answer == "From the service.")
        #expect(seen.withLock { $0 } == ["Bearer secret", "Bearer secret"])
    }

    @Test func aRefusedKeyAndAMissingModelAreSaid() async {
        let refused = StubServer.newPort()
        _ = serve(refused, modelsStatus: 401)
        #expect(await LocalModelGenerator.probe(outside(port: refused), apiKey: "wrong", session: StubServer.session)
                == .keyRefused(address: "api.example.test:\(refused)"))
        let unnamed = StubServer.newPort()
        _ = serve(unnamed)
        #expect(await LocalModelGenerator.probe(outside(port: unnamed, model: ""), apiKey: "k", session: StubServer.session)
                == .chooseModel(address: "api.example.test:\(unnamed)"))
    }

    @Test func anUnreachableServiceIsntTakenForOllama() async {
        let port = StubServer.newPort()   // nothing serves it
        let status = await LocalModelGenerator.probe(outside(port: port), apiKey: "k", session: StubServer.session)
        #expect(status == .unreachable(address: "api.example.test:\(port)"))
        #expect(!status.askReason.contains("ollama"))
    }

    @MainActor @Test func eachServerKeepsItsOwnKeyOutOfTheSettingsFile() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "plinth-keys-\(UUID().uuidString)")
        let keys = InMemoryModelServerKeys()
        let setup = LocalModelSetup(directory: dir, keys: keys, session: StubServer.session)
        setup.update { $0.server = "https://a.example.test/v1"; $0.allowsOutside = true }
        setup.setAPIKey("key-for-a")
        #expect(keys.key(for: "a.example.test") == "key-for-a")
        setup.update { $0.server = "https://b.example.test/v1" }
        #expect(setup.apiKey == "")
        setup.update { $0.server = "https://a.example.test/v1" }
        #expect(setup.apiKey == "key-for-a")
        let saved = try String(contentsOf: dir.appending(path: LocalModelSettings.fileName), encoding: .utf8)
        #expect(!saved.contains("key-for-a"))
        #expect(setup.outsideHost == "a.example.test")
        setup.update { $0.allowsOutside = false }
        #expect(setup.outsideHost == nil)
    }
}

@Suite struct PreferredGeneratorTests {
    @Test func applesModelAnswersWhenItCan() async throws {
        let preferred = PreferredGenerator(primary: FakeTextGenerator(cannedAnswer: "Apple"),
                                           fallback: FakeTextGenerator(cannedAnswer: "Local"))
        #expect(preferred.availability == .available)
        #expect(try await preferred.respond(prompt: "p", instructions: "i") == "Apple")
    }

    @Test func theLocalModelAnswersWhenApplesCant() async throws {
        let apple = FakeTextGenerator(availability: .unavailable(reason: "No Apple Intelligence."))
        let preferred = PreferredGenerator(primary: apple, fallback: FakeTextGenerator(cannedAnswer: "Local"))
        #expect(preferred.availability == .available)
        #expect(try await preferred.respond(prompt: "p", instructions: "i") == "Local")
    }

    @Test func withNeitherItSaysWhyAndWhatToDo() {
        let preferred = PreferredGenerator(primary: FakeTextGenerator(availability: .unavailable(reason: "No Apple Intelligence.")),
                                           fallback: FakeTextGenerator(availability: .unavailable(reason: "Start Ollama.")))
        #expect(preferred.availability == .unavailable(reason: "No Apple Intelligence. Start Ollama."))
    }
}

/// The local model against a stand-in server (a URLProtocol: no network, nothing to install).
/// Each test uses its own port, so the tests can run side by side.
@Suite struct LocalModelServerTests {
    static let models = Data(#"{"object":"list","data":[{"id":"qwen2.5:1.5b","object":"model"}]}"#.utf8)

    static func sse(_ pieces: [String]) -> Data {
        var text = #"data: {"choices":[{"index":0,"delta":{"role":"assistant","content":""}}]}"# + "\n\n"
        for piece in pieces {
            let json = try! JSONSerialization.data(withJSONObject: ["choices": [["index": 0, "delta": ["content": piece]]]])
            text += "data: " + String(decoding: json, as: UTF8.self) + "\n\n"
        }
        return Data((text + "data: [DONE]\n\n").utf8)
    }

    func settings(port: Int, model: String = "") -> LocalModelSettings {
        LocalModelSettings(isEnabled: true, server: "http://localhost:\(port)/v1", model: model)
    }

    func waitUntil(_ generator: LocalModelGenerator, _ done: (LocalModelStatus) -> Bool) async -> LocalModelStatus {
        for _ in 0..<100 where !done(generator.status) { try? await Task.sleep(for: .milliseconds(20)) }
        return generator.status
    }

    @Test func itFindsTheServersModelAndStreamsTheAnswer() async throws {
        let port = StubServer.newPort()
        let asked = Mutex<[String: Any]>([:])
        StubServer.serve(port: port) { request, body in
            if request.url?.path() == "/v1/models" { return (200, Self.models) }
            #expect(request.url?.path() == "/v1/chat/completions")
            asked.withLock { $0 = (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:] }
            return (200, Self.sse(["<think>hmm</think>", "The page ", "says ", "yes."]))
        }
        let generator = LocalModelGenerator(settings: settings(port: port), session: StubServer.session)
        let status = await waitUntil(generator) { $0 != .checking }
        #expect(status == .ready(model: "qwen2.5:1.5b", address: "localhost:\(port)"))
        #expect(generator.availability == .available)

        var partials: [String] = []
        for try await partial in generator.stream(prompt: "Does it?", instructions: "Answer.") { partials.append(partial) }
        #expect(partials == ["The page", "The page says", "The page says yes."])
        #expect(asked.withLock { $0["model"] as? String } == "qwen2.5:1.5b")
    }

    @Test func noServerSaysHowToStartOne() async {
        let port = StubServer.newPort()   // nothing serves it
        let generator = LocalModelGenerator(settings: settings(port: port), session: StubServer.session)
        let status = await waitUntil(generator) { $0 != .checking }
        #expect(status == .noServer(address: "localhost:\(port)"))
        await #expect(throws: AIError.self) {
            for try await _ in generator.stream(prompt: "p", instructions: "i") {}
        }
    }

    @Test func aModelTheServerDoesntHaveIsNamed() async {
        let port = StubServer.newPort()
        StubServer.serve(port: port) { _, _ in (200, Self.models) }
        let status = await LocalModelGenerator.probe(settings(port: port, model: "gemma3"), apiKey: nil, session: StubServer.session)
        #expect(status == .missingModel("gemma3", address: "localhost:\(port)"))
    }

    @Test func aServerElsewhereIsNeverAskedByDefault() async {
        let status = await LocalModelGenerator.probe(LocalModelSettings(isEnabled: true, server: "http://example.com/v1", model: ""),
                                                     apiKey: nil, session: StubServer.session)
        #expect(status == .outsideNotAllowed(address: "example.com"))
        #expect(await LocalModelGenerator.probe(LocalModelSettings(isEnabled: false), apiKey: nil, session: StubServer.session) == .off)
    }

    @Test func theServersErrorIsShown() async throws {
        let port = StubServer.newPort()
        StubServer.serve(port: port) { request, _ in
            request.url?.path() == "/v1/models" ? (200, Self.models)
                : (404, Data(#"{"error":{"message":"model \"qwen2.5:1.5b\" not found, try pulling it first"}}"#.utf8))
        }
        let generator = LocalModelGenerator(settings: settings(port: port), session: StubServer.session)
        _ = await waitUntil(generator) { $0 != .checking }
        do {
            for try await _ in generator.stream(prompt: "p", instructions: "i") {}
            Issue.record("expected an error")
        } catch let error as AIError {
            #expect(error == .unavailable(reason: "model \"qwen2.5:1.5b\" not found, try pulling it first"))
        }
    }

    @Test func newSettingsAreCheckedAgain() async {
        let port = StubServer.newPort()
        StubServer.serve(port: port) { _, _ in (200, Self.models) }
        let generator = LocalModelGenerator(settings: settings(port: port, model: "missing"), session: StubServer.session)
        let changes = Mutex(0)
        generator.setOnChange { changes.withLock { $0 += 1 } }
        #expect(await waitUntil(generator) { $0 != .checking } == .missingModel("missing", address: "localhost:\(port)"))
        generator.update(settings: settings(port: port), apiKey: nil)
        #expect(await waitUntil(generator) { $0.isReady } == .ready(model: "qwen2.5:1.5b", address: "localhost:\(port)"))
        #expect(changes.withLock { $0 } >= 1)
    }
}

/// A stand-in HTTP server: requests to localhost:<port> get what that port's handler returns,
/// and ports with no handler can't be reached.
final class StubServer: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest, Data) -> (Int, Data)
    private static let handlers = Mutex<[Int: Handler]>([:])
    private static let nextPort = Mutex(40_000)

    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubServer.self]
        return URLSession(configuration: configuration)
    }()

    static func newPort() -> Int { nextPort.withLock { $0 += 1; return $0 } }
    static func serve(port: Int, _ handler: @escaping Handler) { handlers.withLock { $0[port] = handler } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let handler = Self.handlers.withLock({ $0[url.port ?? 80] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let (status, body) = handler(request, Self.body(of: request))
        let type = status == 200 && url.path().hasSuffix("chat/completions") ? "text/event-stream" : "application/json"
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": type])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
