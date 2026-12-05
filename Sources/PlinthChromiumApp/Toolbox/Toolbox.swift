import AppKit
import SwiftUI
import Observation
import PlinthModel

/// The Toolbox's tools, in sidebar order. Opened from the Flutter bar's DevTools menu and View ▸ Toolbox.
enum ToolboxTool: String, CaseIterable, Identifiable, Codable, Sendable {
    case jsonToDart, markdown, request
    var id: String { rawValue }

    var title: String {
        switch self {
        case .jsonToDart: "JSON to Dart"
        case .markdown: "File to Markdown"
        case .request: "Request"
        }
    }

    var symbol: String {
        switch self {
        case .jsonToDart: "curlybraces"
        case .markdown: "doc.richtext"
        case .request: "paperplane"
        }
    }

    var subtitle: String {
        switch self {
        case .jsonToDart: "Model classes from JSON"
        case .markdown: "Word, PDF, pages, CSV"
        case .request: "Call an API"
        }
    }
}

/// One sent request, for the history list. Kept without passwords, tokens and keys.
struct RequestHistoryEntry: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var draft: RequestDraft
    var status: Int?
    var duration: Double?
    var date: Date
}

/// What the Toolbox keeps between launches, in toolbox.json beside state.json.
struct ToolboxPreferences: Codable, Equatable, Sendable {
    var device = "iphone-16"
    var dart = DartOptions()
    var dartInput = ""
    var markdown = MarkdownOptions()
    var request = RequestDraft()
    var history: [RequestHistoryEntry] = []
    var saved: [RequestDraft] = []
    var variables: [RequestDraft.Field] = []
    var dartClient = "http"
    var tool: ToolboxTool = .jsonToDart

    static let historyLimit = 100
    /// Bigger JSON isn't kept for next time.
    static let inputLimit = 256 * 1024

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ToolboxPreferences()
        func v<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback }
        device = v(.device, d.device)
        dart = v(.dart, d.dart)
        dartInput = v(.dartInput, d.dartInput)
        markdown = v(.markdown, d.markdown)
        request = v(.request, d.request)
        history = v(.history, d.history)
        saved = v(.saved, d.saved)
        variables = v(.variables, d.variables)
        dartClient = v(.dartClient, d.dartClient)
        tool = v(.tool, d.tool)
    }

    /// As written to disk: secrets out, history trimmed.
    var forDisk: ToolboxPreferences {
        var copy = self
        copy.request = request.withoutSecrets
        copy.history = Array(history.prefix(Self.historyLimit)).map { var e = $0; e.draft = e.draft.withoutSecrets; return e }
        copy.saved = saved.map(\.withoutSecrets)
        copy.variables = variables.map { var f = $0; if f.secret { f.value = "" }; return f }
        if dartInput.utf8.count > Self.inputLimit { copy.dartInput = "" }
        return copy
    }
}

/// Where File to Markdown's text came from, so a change of options can read it again.
enum MarkdownInput {
    case file(URL)
    case html(String, base: URL?)
    case attributed(NSAttributedString)
    case text(String)
}

@MainActor
@Observable
final class ToolboxController: NSObject {
    @ObservationIgnored unowned let app: ChromiumApp
    var preferences: ToolboxPreferences {
        didSet { if preferences != oldValue { scheduleSave() } }
    }
    var selected: ToolboxTool = .jsonToDart {
        didSet { preferences.tool = selected }
    }

    // JSON to Dart
    private(set) var dartResult: Result<DartGenerator.Output, DartGenerator.Failure>?

    // File to Markdown
    @ObservationIgnored private(set) var markdownInput: MarkdownInput?
    private(set) var markdownConversion: MarkdownConversion?
    private(set) var markdownText = ""
    private(set) var markdownError: String?
    private(set) var markdownBusy = false
    @ObservationIgnored private var markdownTask: Task<Void, Never>?

    // Request
    /// Secrets typed this session: the saved draft has none.
    var draft = RequestDraft()
    private(set) var response: RequestResponse? {
        didSet { describeResponse() }
    }
    /// The body as text, once per response: as it came, and laid out if it's JSON or XML.
    private(set) var responseText = ""
    private(set) var responsePretty: String?
    private(set) var responseError: String?
    private(set) var sending = false
    @ObservationIgnored private var sendTask: Task<Void, Never>?
    @ObservationIgnored let runner = RequestRunner()

    @ObservationIgnored private var window: NSWindow?
    @ObservationIgnored private var saveScheduled = false
    @ObservationIgnored private var placed = false

    init(app: ChromiumApp) {
        self.app = app
        preferences = Self.load(from: app.storageDirectory)
        super.init()
        selected = preferences.tool
        draft = preferences.request
        regenerateDart()
    }

    // MARK: Storage

    private static func file(in directory: URL?) -> URL? { directory?.appendingPathComponent("toolbox.json") }

    private static func load(from directory: URL?) -> ToolboxPreferences {
        guard let url = file(in: directory), let data = try? Data(contentsOf: url),
              let value = try? JSONDecoder().decode(ToolboxPreferences.self, from: data) else { return ToolboxPreferences() }
        return value
    }

    private func scheduleSave() {
        guard !saveScheduled else { return }
        saveScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self else { return }
            self.saveScheduled = false
            self.save()
        }
    }

    func save() {
        guard let url = Self.file(in: app.storageDirectory) else { return }
        var value = preferences
        value.request = draft
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(value.forDisk) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    // MARK: Window

    func open(_ tool: ToolboxTool) {
        selected = tool
        let window = self.window ?? makeWindow()
        self.window = window
        if !placed { window.center(); placed = true }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    var isOpen: Bool { window?.isVisible == true }
    var toolboxWindow: NSWindow? { window }

    func close() { window?.performClose(nil) }

    private func makeWindow() -> NSWindow {
        let window = ToolboxWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 740),
                                   styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                   backing: .buffered, defer: false)
        window.title = "Toolbox"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 900, height: 560)
        window.setFrameAutosaveName("LintelToolbox")
        window.tabbingMode = .disallowed
        let glass = NSVisualEffectView()
        glass.material = .underWindowBackground
        glass.blendingMode = .behindWindow
        glass.state = .followsWindowActiveState
        let host = NSHostingView(rootView: ToolboxRoot(app: app, toolbox: self))
        host.translatesAutoresizingMaskIntoConstraints = false
        glass.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: glass.leadingAnchor), host.trailingAnchor.constraint(equalTo: glass.trailingAnchor),
            host.topAnchor.constraint(equalTo: glass.topAnchor), host.bottomAnchor.constraint(equalTo: glass.bottomAnchor),
        ])
        window.contentView = glass
        return window
    }

    // MARK: JSON to Dart

    var dartInput: String {
        get { preferences.dartInput }
        set { preferences.dartInput = newValue; regenerateDart() }
    }

    var dartOptions: DartOptions {
        get { preferences.dart }
        set { preferences.dart = newValue; regenerateDart() }
    }

    func regenerateDart() {
        let text = preferences.dartInput
        dartResult = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : DartGenerator.generate(text, preferences.dart)
    }

    /// Request ▸ Convert to Dart: the response's JSON, named after the URL's last part.
    func convertToDart(_ json: String, suggestedName: String?) {
        if let suggestedName, !suggestedName.isEmpty {
            var options = preferences.dart
            options.rootName = DartGenerator.pascalCase(DartGenerator.singular(suggestedName))
            preferences.dart = options
        }
        dartInput = json
        open(.jsonToDart)
    }

    // MARK: File to Markdown

    var markdownOptions: MarkdownOptions {
        get { preferences.markdown }
        set {
            let old = preferences.markdown
            preferences.markdown = newValue
            if old != newValue { reconvert() }
        }
    }

    func convertMarkdown(_ input: MarkdownInput) {
        markdownInput = input
        reconvert()
    }

    func clearMarkdown() {
        markdownTask?.cancel()
        markdownInput = nil
        markdownConversion = nil
        markdownText = ""
        markdownError = nil
        markdownBusy = false
    }

    private func reconvert() {
        guard let input = markdownInput else { return }
        let options = preferences.markdown
        markdownTask?.cancel()
        markdownBusy = true
        markdownError = nil
        switch input {
        case .html(let html, let base):
            finish(.success(FileToMarkdown.convert(html: html, base: base, options)), options)
        case .attributed(let text):
            finish(.success(FileToMarkdown.convert(attributed: text, options)), options)
        case .text(let text):
            finish(.success(MarkdownConversion(document: MarkdownReaders.text(text, options), kind: "Text", name: "Pasted")), options)
        case .file(let url):
            markdownTask = Task { [weak self] in
                let result = await Task.detached(priority: .userInitiated) { () -> Result<MarkdownConversion, Error> in
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    return Result { try FileToMarkdown.convert(url, options) }
                }.value
                guard !Task.isCancelled else { return }
                self?.finish(result, options)
            }
        }
    }

    private func finish(_ result: Result<MarkdownConversion, Error>, _ options: MarkdownOptions) {
        markdownBusy = false
        switch result {
        case .success(let conversion):
            markdownConversion = conversion
            markdownText = MarkdownWriter.write(conversion.document, options, source: conversion.source)
            markdownError = conversion.document.blocks.isEmpty ? "Nothing to convert: Lintel found no text." : nil
        case .failure(let error):
            markdownConversion = nil
            markdownText = ""
            markdownError = error.localizedDescription
        }
    }

    /// The front page's HTML, from the window Lintel was last used in.
    func convertFrontPage() {
        guard let window = app.keyWindowID ?? app.store.windows.first?.id, let page = app.store.window(window)?.selectedPageID,
              let browser = app.pool.existing(page) else {
            markdownError = "Open a page in Lintel first."
            return
        }
        let base = URL(string: browser.address)
        markdownBusy = true
        browser.evaluateJavaScript("document.documentElement.outerHTML") { [weak self] value in
            let html = value as? String
            // The completion runs on the main thread.
            MainActor.assumeIsolated {
                guard let self else { return }
                guard let html, !html.isEmpty else {
                    self.markdownBusy = false
                    self.markdownError = "Lintel couldn't read this page."
                    return
                }
                self.convertMarkdown(.html(html, base: base))
            }
        }
    }

    /// The clipboard: HTML or rich text if it has some, else plain text.
    func convertPasteboard(_ pasteboard: NSPasteboard = .general) {
        if let html = pasteboard.string(forType: .html) {
            convertMarkdown(.html(html, base: nil))
        } else if let data = pasteboard.data(forType: .rtf), let text = NSAttributedString(rtf: data, documentAttributes: nil) {
            convertMarkdown(.attributed(text))
        } else if let text = pasteboard.string(forType: .string), !text.isEmpty {
            if let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)), url.isFileURL {
                convertMarkdown(.file(url))
            } else {
                convertMarkdown(.text(text))
            }
        } else {
            markdownError = "The clipboard has no text."
        }
    }

    /// A link: downloaded with the Request tool's session (no browser cookies), then read by its type.
    func convertLink(_ address: String) {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            markdownError = "That isn't a web address."
            return
        }
        markdownBusy = true
        markdownError = nil
        markdownTask?.cancel()
        markdownTask = Task { [weak self] in
            do {
                var request = URLRequest(url: url, timeoutInterval: 30)
                request.setValue("text/html,application/xhtml+xml,*/*;q=0.8", forHTTPHeaderField: "Accept")
                let response = try await self?.runner.send(PreparedRequest(request: request, followRedirects: true, trustLocalCertificates: false))
                guard let self, let response, !Task.isCancelled else { return }
                guard (200..<300).contains(response.status) else {
                    self.markdownBusy = false
                    self.markdownError = "The server answered \(response.status) \(response.statusText)."
                    return
                }
                if response.isHTML || response.contentType.isEmpty, let html = response.text {
                    self.convertMarkdown(.html(html, base: response.url ?? url))
                } else {
                    // Anything else (a PDF, a Word file) is read from a file of its own.
                    let name = (response.url ?? url).lastPathComponent.isEmpty ? "download" : (response.url ?? url).lastPathComponent
                    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LintelToolbox-\(UUID().uuidString)")
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let file = folder.appendingPathComponent(name)
                    try response.body.write(to: file)
                    self.convertMarkdown(.file(file))
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.markdownBusy = false
                self.markdownError = RequestRunner.explain(error)
            }
        }
    }

    /// Writes the Markdown, and its pictures into a folder beside it.
    func saveMarkdown(to url: URL) throws {
        try Data(markdownText.utf8).write(to: url, options: .atomic)
        guard let conversion = markdownConversion, !conversion.document.images.isEmpty, preferences.markdown.images == .files else { return }
        let folder = url.deletingLastPathComponent().appendingPathComponent(FileToMarkdown.imageFolder(for: conversion.name), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for image in conversion.document.images {
            try image.data.write(to: folder.appendingPathComponent(image.name), options: .atomic)
        }
    }

    // MARK: Request

    var variables: [RequestDraft.Field] {
        get { preferences.variables }
        set { preferences.variables = newValue }
    }

    func prepared() throws -> PreparedRequest {
        try PreparedRequest.prepare(draft, variables: RequestVariables(preferences.variables))
    }

    func send() {
        sendTask?.cancel()
        responseError = nil
        let prepared: PreparedRequest
        do { prepared = try self.prepared() } catch {
            responseError = error.localizedDescription
            response = nil
            return
        }
        sending = true
        let sent = draft
        let started = Date()
        sendTask = Task { [weak self] in
            do {
                let response = try await self?.runner.send(prepared)
                guard let self, !Task.isCancelled else { return }
                self.response = response
                self.sending = false
                self.remember(sent, status: response?.status, duration: response?.duration)
            } catch {
                guard let self else { return }
                self.sending = false
                if (error as? URLError)?.code == .cancelled || Task.isCancelled { self.responseError = "Stopped."; return }
                self.response = nil
                self.responseError = RequestRunner.explain(error)
                self.remember(sent, status: nil, duration: Date().timeIntervalSince(started))
            }
        }
    }

    private func describeResponse() {
        guard let response else { responseText = ""; responsePretty = nil; return }
        if response.isImage { responseText = ""; responsePretty = nil; return }
        let text = response.text ?? "(\(response.body.count) bytes that aren't text)"
        responseText = text
        responsePretty = nil
        guard response.body.count < 8_000_000 else { return }
        if response.isJSON, let json = try? OrderedJSON.parse(text) {
            responsePretty = json.text(indent: 2)
        }
    }

    func stopSending() {
        sendTask?.cancel()
        sending = false
        responseError = "Stopped."
    }

    private func remember(_ draft: RequestDraft, status: Int?, duration: Double?) {
        var history = preferences.history
        history.insert(RequestHistoryEntry(draft: draft.withoutSecrets, status: status, duration: duration, date: Date()), at: 0)
        preferences.history = Array(history.prefix(ToolboxPreferences.historyLimit))
    }

    /// Back to a request from history or the saved list. Secrets typed this session stay, as history has none.
    func restore(_ old: RequestDraft) {
        var restored = old
        restored.id = UUID()
        if restored.auth.kind == draft.auth.kind {
            if restored.auth.token.isEmpty { restored.auth.token = draft.auth.token }
            if restored.auth.password.isEmpty { restored.auth.password = draft.auth.password }
            if restored.auth.keyValue.isEmpty { restored.auth.keyValue = draft.auth.keyValue }
        }
        for (i, header) in restored.headers.enumerated() where header.value.isEmpty {
            if let current = draft.headers.first(where: { $0.name.lowercased() == header.name.lowercased() && !$0.value.isEmpty }) {
                restored.headers[i].value = current.value
            }
        }
        draft = restored
        response = nil
        responseError = nil
    }

    func saveRequest(named name: String) {
        var copy = draft
        copy.name = name
        copy.id = UUID()
        preferences.saved.removeAll { $0.name == name }
        preferences.saved.insert(copy, at: 0)
    }

    func newRequest() {
        draft = RequestDraft()
        response = nil
        responseError = nil
    }

    func importCurl(_ command: String) throws {
        draft = try RequestCode.fromCurl(command)
        response = nil
        responseError = nil
    }

    // MARK: Menus

    /// View ▸ Device Frame and View ▸ Toolbox.
    func menuItems() -> [NSMenuItem] {
        let device = NSMenuItem(title: "Show as Device", action: #selector(menuDeviceFrame(_:)), keyEquivalent: "m")
        device.keyEquivalentModifierMask = [.command, .shift]
        device.target = self
        let item = NSMenuItem(title: "Toolbox", action: nil, keyEquivalent: "")
        let menu = NSMenu(title: "Toolbox")
        for tool in ToolboxTool.allCases {
            let entry = NSMenuItem(title: tool.title, action: #selector(menuOpenTool(_:)), keyEquivalent: "")
            entry.representedObject = tool.rawValue
            entry.target = self
            menu.addItem(entry)
        }
        item.submenu = menu
        return [device, item]
    }

    /// The page in front of the window Lintel was last used in.
    var frontPage: PageID? {
        guard let window = app.keyWindowID else { return nil }
        return app.store.window(window)?.selectedPageID
    }

    @objc func menuDeviceFrame(_ sender: Any?) {
        guard let page = frontPage else { return }
        app.devices.toggle(page)
    }

    @objc func menuOpenTool(_ sender: NSMenuItem) {
        guard let tool = (sender.representedObject as? String).flatMap(ToolboxTool.init(rawValue:)) else { return }
        open(tool)
    }
}

extension ToolboxController: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(menuDeviceFrame(_:)):
            let framed = frontPage.map(app.devices.isFramed) ?? false
            item.title = framed ? "Stop Showing as Device" : "Show as Device"
            return frontPage != nil
        default: return true
        }
    }
}

/// Escape closes it, like Settings.
final class ToolboxWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) { performClose(sender) }
}
