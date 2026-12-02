import Foundation
import PlinthAI
import PlinthModel
import Synchronization

// A model server for Ask and page summaries on Macs that can't run Apple's on-device model (Intel
// Macs, or Apple Intelligence off). It speaks the OpenAI chat API. By default only a server on this
// Mac is used (Ollama, llama.cpp's llama-server, LM Studio), so page text never leaves it. A service
// outside this Mac needs the person's say-so, https and an API key, and then Ask sends the page's
// text there; summaries go only if they allow that too, as they would send pages without being asked.

/// The model server choices from Settings → On-device AI, saved in `<storage>/local-model.json`.
/// `PLINTH_LOCAL_MODEL_URL` and `PLINTH_LOCAL_MODEL` override the server and the model. The API key is
/// not in here: it is in the Keychain (`ModelServerKeyStoring`).
struct LocalModelSettings: Codable, Equatable, Sendable {
    static let fileName = "local-model.json"
    /// Ollama's address. llama-server is http://localhost:8080/v1 and LM Studio http://localhost:1234/v1.
    static let defaultServer = "http://localhost:11434/v1"
    /// A small model that runs on a Mac's processor and knows many languages, for the setup hints.
    static let suggestedModel = "qwen2.5:1.5b"

    var isEnabled = true
    var server = defaultServer
    /// The model's name on the server. Empty: the first one it lists (on this Mac only).
    var model = ""
    /// A server outside this Mac may be used. Off until the person turns it on.
    var allowsOutside = false
    /// With a server outside this Mac, resume card summaries use it too. Off by default: they are
    /// made without being asked, whenever a site comes back from the shelf.
    var summariesOutside = false

    var serverURL: URL? { OpenAIChat.serverURL(server) }

    /// The server's host when it isn't on this Mac.
    var outsideHost: String? {
        guard let url = serverURL, !OpenAIChat.isOnThisMac(url) else { return nil }
        return url.host()
    }

    static func load(from directory: URL, environment: [String: String] = ProcessInfo.processInfo.environment) -> LocalModelSettings {
        var settings = (try? Data(contentsOf: directory.appending(path: fileName)))
            .flatMap { try? JSONDecoder().decode(LocalModelSettings.self, from: $0) } ?? LocalModelSettings()
        if let server = environment["PLINTH_LOCAL_MODEL_URL"], !server.isEmpty { settings.server = server }
        if let model = environment["PLINTH_LOCAL_MODEL"] { settings.model = model }
        return settings
    }

    func save(to directory: URL) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(self).write(to: directory.appending(path: Self.fileName), options: .atomic)
        } catch {
            // Keep the choice in memory; the next change tries to write again.
        }
    }
}

extension LocalModelSettings {
    /// Missing keys (a file from before they existed) keep their defaults.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = LocalModelSettings()
        self.init(isEnabled: try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? d.isEnabled,
                  server: try c.decodeIfPresent(String.self, forKey: .server) ?? d.server,
                  model: try c.decodeIfPresent(String.self, forKey: .model) ?? d.model,
                  allowsOutside: try c.decodeIfPresent(Bool.self, forKey: .allowsOutside) ?? d.allowsOutside,
                  summariesOutside: try c.decodeIfPresent(Bool.self, forKey: .summariesOutside) ?? d.summariesOutside)
    }
}

/// Where the model server stands, with what to tell the person.
enum LocalModelStatus: Equatable, Sendable {
    case off
    case checking
    case badAddress
    /// The server isn't on this Mac and the person hasn't allowed that.
    case outsideNotAllowed(address: String)
    case needsHTTPS(address: String)
    case needsKey(address: String)
    case keyRefused(address: String)
    /// A service outside this Mac needs the model named.
    case chooseModel(address: String)
    /// Nothing answers on this Mac.
    case noServer(address: String)
    /// A service outside this Mac can't be reached.
    case unreachable(address: String)
    case notAModelServer(address: String)
    case noModels(address: String)
    case missingModel(String, address: String)
    case ready(model: String, address: String)

    var availability: AIAvailability {
        if case .ready = self { return .available }
        return .unavailable(reason: askReason)
    }

    /// Follows Apple's model's reason in Ask and the AI settings, so it says what to do instead.
    var askReason: String {
        switch self {
        case .off: "To use a model server instead, turn it on in Settings → On-device AI."
        case .checking: "Looking for the model server…"
        case .badAddress: "To use a model server instead, fix its address in Settings → On-device AI."
        case .outsideNotAllowed(let address):
            "\(address) isn’t on this Mac. To use it, turn on “Allow a server outside this Mac” in Settings → On-device AI. Ask then sends the page’s text there."
        case .needsHTTPS(let address): "Use an https address for \(address), so the page’s text and your key are encrypted on the way."
        case .needsKey(let address): "\(address) needs an API key. Add it in Settings → On-device AI."
        case .keyRefused(let address): "\(address) turned down the API key. Check it in Settings → On-device AI."
        case .chooseModel(let address): "Choose which model to use at \(address), in Settings → On-device AI."
        case .noServer(let address):
            "To use a local model instead, install Ollama and run “ollama pull \(LocalModelSettings.suggestedModel)” (or start llama.cpp’s server or LM Studio) at \(address), then try again."
        case .unreachable(let address): "Plinth can’t reach \(address). Check the internet connection and try again."
        case .notAModelServer(let address): "The server at \(address) doesn’t answer like a model server (it needs the OpenAI chat API)."
        case .noModels(let address):
            "The model server at \(address) has no models yet. Run “ollama pull \(LocalModelSettings.suggestedModel)”, for example."
        case .missingModel(let model, let address):
            "The model server at \(address) doesn’t have “\(model)”. Download it (ollama pull \(model)) or choose another in Settings → On-device AI."
        case .ready(let model, let address): "Using \(model) at \(address)."
        }
    }

    /// The short line under the model server settings.
    var settingsText: String {
        switch self {
        case .off: "Off."
        case .checking: "Looking for the server…"
        case .badAddress: "That isn’t a web address. Try \(LocalModelSettings.defaultServer)."
        case .outsideNotAllowed(let address):
            "\(address) isn’t on this Mac. Turn on “Allow a server outside this Mac” to use it."
        case .noServer(let address):
            "No model server is answering at \(address). Install Ollama and run “ollama pull \(LocalModelSettings.suggestedModel)”, or start llama.cpp’s server or LM Studio."
        case .ready(let model, let address): "Ready: \(model) at \(address)."
        default: askReason
        }
    }

    var isReady: Bool { if case .ready = self { true } else { false } }
}

/// `TextGenerating` backed by a model server. `availability` is the result of the last check of the
/// server (`GET /models`), checked again in the background once it is a few seconds old; `onChange`
/// hears when it changes, so the app can refresh what it shows.
final class LocalModelGenerator: TextGenerating, Sendable {
    /// Characters of instructions and prompt per request, as for Apple's model: about 3,000 tokens,
    /// which fits the 4,096-token context Ollama and llama.cpp give a model by default.
    let contextCharacterBudget = 9000
    /// How old a check may be before `availability` starts another.
    static let recheckAfter: TimeInterval = 5
    /// Waiting for the first word on a Mac's processor can take a while; this is the longest pause.
    static let answerTimeout: TimeInterval = 300

    private struct State {
        var settings: LocalModelSettings
        var apiKey: String?
        var status: LocalModelStatus = .checking
        var checkedAt: Date?
        var checking = false
        /// Bumped when the settings or the key change, so a check of the old ones is ignored.
        var generation = 0
        var onChange: (@Sendable () -> Void)?
    }

    private let state: Mutex<State>
    private let session: URLSession

    init(settings: LocalModelSettings, apiKey: String? = nil, session: URLSession = .shared) {
        self.state = Mutex(State(settings: settings, apiKey: apiKey))
        self.session = session
        check()
    }

    var status: LocalModelStatus { state.withLock { $0.status } }
    var settings: LocalModelSettings { state.withLock { $0.settings } }

    func setOnChange(_ onChange: @escaping @Sendable () -> Void) {
        state.withLock { $0.onChange = onChange }
    }

    /// New settings or key from Settings: checked straight away.
    func update(settings: LocalModelSettings, apiKey: String?) {
        let changed = state.withLock { s -> Bool in
            guard s.settings != settings || s.apiKey != apiKey else { return false }
            s.settings = settings
            s.apiKey = apiKey
            s.generation += 1
            s.status = settings.isEnabled ? .checking : .off
            return true
        }
        if changed {
            notify()
            check()
        }
    }

    // MARK: TextGenerating

    var availability: AIAvailability {
        let (status, stale) = state.withLock { s in
            (s.status, !s.checking && (s.checkedAt.map { Date().timeIntervalSince($0) > Self.recheckAfter } ?? true))
        }
        if stale { check() }
        return status.availability
    }

    func stream(prompt: String, instructions: String) -> AsyncThrowingStream<String, Error> {
        let (settings, apiKey, status) = state.withLock { ($0.settings, $0.apiKey, $0.status) }
        let session = self.session
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard case .ready(let model, _) = status, let server = settings.serverURL else {
                        throw AIError.unavailable(reason: status.askReason)
                    }
                    let answer = Self.answer(server: server, model: model, apiKey: apiKey, prompt: prompt,
                                             instructions: instructions, session: session)
                    for try await partial in answer {
                        try Task.checkCancellation()
                        continuation.yield(partial)
                    }
                    continuation.finish()
                } catch let error as URLError where Self.meansNoServer(error) {
                    let address = settings.serverURL.map(OpenAIChat.shortAddress) ?? settings.server
                    let gone: LocalModelStatus = settings.outsideHost == nil ? .noServer(address: address) : .unreachable(address: address)
                    self.record(gone)
                    continuation.finish(throwing: AIError.unavailable(reason: gone.askReason))
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Checking the server

    /// Checks the server in the background, unless a check is already running.
    func check() {
        guard let start = state.withLock({ s -> (settings: LocalModelSettings, apiKey: String?, generation: Int)? in
            guard !s.checking else { return nil }
            s.checking = true
            return (s.settings, s.apiKey, s.generation)
        }) else { return }
        let session = self.session
        Task.detached { [self] in
            let status = await Self.probe(start.settings, apiKey: start.apiKey, session: session)
            let (changed, again) = state.withLock { s -> (Bool, Bool) in
                s.checking = false
                guard s.generation == start.generation else { return (false, true) }
                s.checkedAt = Date()
                let changed = s.status != status
                s.status = status
                return (changed, false)
            }
            if changed { notify() }
            if again { check() }
        }
    }

    /// Checks the server now and waits for the answer (Ask, before it says there is no model).
    func checkNow() async {
        let (settings, apiKey, generation) = state.withLock { ($0.settings, $0.apiKey, $0.generation) }
        let status = await Self.probe(settings, apiKey: apiKey, session: session)
        let changed = state.withLock { s -> Bool in
            guard s.generation == generation else { return false }
            s.checkedAt = Date()
            guard s.status != status else { return false }
            s.status = status
            return true
        }
        if changed { notify() }
    }

    static func probe(_ settings: LocalModelSettings, apiKey: String?, session: URLSession) async -> LocalModelStatus {
        guard settings.isEnabled else { return .off }
        guard let server = settings.serverURL else { return .badAddress }
        let address = OpenAIChat.shortAddress(server)
        let outside = !OpenAIChat.isOnThisMac(server)
        let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasKey = !(key ?? "").isEmpty
        let wanted = settings.model.trimmingCharacters(in: .whitespacesAndNewlines)
        if outside {
            // Nothing is sent outside this Mac (not even this check) until every condition holds.
            guard settings.allowsOutside else { return .outsideNotAllowed(address: address) }
            guard server.scheme?.lowercased() == "https" else { return .needsHTTPS(address: address) }
            guard hasKey else { return .needsKey(address: address) }
        }
        var request = URLRequest(url: server.appending(path: "models"))
        request.timeoutInterval = outside ? 10 : 3
        if hasKey, let key { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401 || status == 403 { return hasKey ? .keyRefused(address: address) : .needsKey(address: address) }
            guard status == 200, let offered = OpenAIChat.modelIDs(fromModelsResponse: data) else {
                return .notAModelServer(address: address)
            }
            if outside {
                // A service's list can be long or name models differently from its chat API, so the
                // chosen name is used as given.
                return wanted.isEmpty ? .chooseModel(address: address) : .ready(model: wanted, address: address)
            }
            guard !offered.isEmpty else { return .noModels(address: address) }
            guard let model = OpenAIChat.chooseModel(preferred: wanted, offered: offered) else {
                return .missingModel(wanted, address: address)
            }
            return .ready(model: model, address: address)
        } catch {
            return outside ? .unreachable(address: address) : .noServer(address: address)
        }
    }

    private func record(_ status: LocalModelStatus) {
        let changed = state.withLock { s -> Bool in
            s.checkedAt = Date()
            guard s.status != status else { return false }
            s.status = status
            return true
        }
        if changed { notify() }
    }

    private func notify() {
        state.withLock { $0.onChange }?()
    }

    private static func meansNoServer(_ error: URLError) -> Bool {
        [.cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .notConnectedToInternet].contains(error.code)
    }

    // MARK: Answering

    /// Streams the answer so far (cumulative, as `TextGenerating` wants it).
    static func answer(server: URL, model: String, apiKey: String?, prompt: String, instructions: String,
                       session: URLSession) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var request = URLRequest(url: server.appending(path: "chat/completions"))
                    request.httpMethod = "POST"
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    if let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
                        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
                    }
                    request.timeoutInterval = answerTimeout
                    request.httpBody = OpenAIChat.chatBody(model: model, instructions: instructions, prompt: prompt, stream: true)
                    let (bytes, response) = try await session.bytes(for: request)
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard status == 200 else {
                        var body = Data()
                        for try await byte in bytes {
                            body.append(byte)
                            if body.count > 64_000 { break }
                        }
                        throw AIError.unavailable(reason: OpenAIChat.errorMessage(fromResponse: body)
                                                  ?? "The model server answered with an error (HTTP \(status)).")
                    }
                    var raw = "", shown = "", other = ""
                    lines: for try await line in bytes.lines {
                        try Task.checkCancellation()
                        switch OpenAIChat.event(fromLine: line) {
                        case .text(let piece):
                            raw += piece
                            let visible = OpenAIChat.visibleAnswer(raw)
                            if visible != shown {
                                shown = visible
                                continuation.yield(visible)
                            }
                        case .done:
                            break lines
                        case .error(let message):
                            throw AIError.unavailable(reason: message)
                        case .skip:
                            if !line.hasPrefix("data:") { other += line + "\n" }
                        }
                    }
                    // A server that ignored "stream" sends the whole answer as one JSON object.
                    if raw.isEmpty, let content = OpenAIChat.messageContent(fromResponse: Data(other.utf8)) {
                        shown = OpenAIChat.visibleAnswer(content)
                        if !shown.isEmpty { continuation.yield(shown) }
                    }
                    if shown.isEmpty { throw AIError.unavailable(reason: "The model gave no answer. Try again, or try another model.") }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Apple's on-device model when this Mac can run it, otherwise the model server. When neither can,
/// it says why Apple's can't and how to set up the other.
struct PreferredGenerator: TextGenerating {
    let primary: any TextGenerating
    let fallback: any TextGenerating

    var contextCharacterBudget: Int { min(primary.contextCharacterBudget, fallback.contextCharacterBudget) }

    var availability: AIAvailability {
        let first = primary.availability
        if first.isAvailable { return first }
        let second = fallback.availability
        if second.isAvailable { return second }
        guard case .unavailable(let why) = first else { return first }
        guard case .unavailable(let instead) = second else { return first }
        return .unavailable(reason: why + " " + instead)
    }

    private var active: any TextGenerating { primary.availability.isAvailable ? primary : fallback }

    func stream(prompt: String, instructions: String) -> AsyncThrowingStream<String, Error> {
        active.stream(prompt: prompt, instructions: instructions)
    }

    func prewarm(instructions: String) {
        // Only Apple's model: warming the server's would load it (or send something) before anyone asks.
        if primary.availability.isAvailable { primary.prewarm(instructions: instructions) }
    }
}
