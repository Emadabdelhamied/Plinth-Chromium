import AppKit
import Observation
import PlinthCEF
import PlinthModel

// The Flutter bar: a development tool for Flutter web apps. A page served from this Mac that turns out to be
// a Flutter app in debug mode gets a small bar over it, with hot reload, hot restart, the app's log and
// DevTools. Lintel can also run a project itself (View ▸ Flutter ▸ Run Flutter App…): it starts
// `flutter run -d web-server` and opens the app in a page.
//
// The log is the page's own console (read over the page's DevTools protocol session, no debugging port)
// plus, for Lintel's runs, what flutter says. Reloads go to flutter: through `flutter run --machine` for
// Lintel's runs, through the app's VM service for runs started elsewhere (FlutterDiscovery finds it).

/// A page found to be a Flutter app in development.
struct FlutterPageState: Equatable {
    var origin: String
    var probe: FlutterPageProbe
}

/// What one window's bar shows.
struct FlutterBarTarget: Equatable {
    var session: UUID
    /// The page it sits on; nil while a run started from this window has no page yet.
    var page: PageID?
}

/// Per-window bar state.
struct FlutterBarState: Equatable {
    var target: FlutterBarTarget?
    var logsOpen = false
    var errorsOnly = false
    var minimised = false
    /// Room the page leaves for the bar (points).
    var maxWidth: CGFloat = 640
}

/// Lintel's remembered Flutter choices, in `flutter.json` beside state.json (so scratch profiles keep their own).
struct FlutterChoices: Codable, Equatable {
    /// The `flutter` command chosen by hand when none was found.
    var sdk: String?
    var lastProject: String?
}

@MainActor
@Observable
final class FlutterController: NSObject {
    @ObservationIgnored unowned let app: ChromiumApp
    private(set) var sessions: [FlutterSession] = []
    private(set) var pages: [PageID: FlutterPageState] = [:]
    var bars: [WindowID: FlutterBarState] = [:]

    @ObservationIgnored var barWindows: [WindowID: FlutterBarWindow] = [:]
    @ObservationIgnored private var probes: [PageID: Task<Void, Never>] = [:]
    /// Pages whose console the log reads, with the browser it was turned on for.
    @ObservationIgnored private var consoles: [PageID: ObjectIdentifier] = [:]
    @ObservationIgnored private var discoveries: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var choicesCache: FlutterChoices?
    /// Probing waits for Flutter to start after the page loads: these many seconds, one try after another.
    @ObservationIgnored var probeDelays: [Double] = [0.3, 1, 2, 4, 8]

    init(app: ChromiumApp) {
        self.app = app
        super.init()
    }

    func session(_ id: UUID?) -> FlutterSession? { id.flatMap { id in sessions.first { $0.id == id } } }

    // MARK: Pages

    /// A page started or finished loading: once it has, look at whether it is a Flutter app.
    func pageLoadingChanged(_ id: PageID) {
        guard let browser = app.pool.existing(id), !browser.isLoading else { return }
        guard let url = URL(string: browser.address), FlutterAddress.isLocal(url), let origin = FlutterAddress.origin(url) else {
            if pages[id] != nil || consoles[id] != nil { forget(id) }
            return
        }
        probes[id]?.cancel()
        probes[id] = Task { @MainActor [weak self] in
            guard let self else { return }
            for delay in self.probeDelays {
                try? await Task.sleep(for: .seconds(delay))
                if Task.isCancelled { return }
                guard let browser = self.app.pool.existing(id) else { return }
                let value: Any? = await withCheckedContinuation { done in
                    browser.evaluateJavaScript(FlutterPageProbe.script) { done.resume(returning: $0) }
                }
                if Task.isCancelled { return }
                if let probe = FlutterPageProbe(value), probe.isDebug || self.lintelSession(origin: origin) != nil {
                    self.found(id, origin: origin, probe: probe, browser: browser)
                    return
                }
            }
            // Not a Flutter app in development (or not any more).
            if self.pages[id] != nil { self.forget(id) }
        }
    }

    private func found(_ id: PageID, origin: String, probe: FlutterPageProbe, browser: PCEFBrowser) {
        pages[id] = FlutterPageState(origin: origin, probe: probe)
        readConsole(of: id, browser: browser)
        if let session = sessions.first(where: { $0.origin == origin }) {
            if session.kind == .lintel, session.phase == .waitingForPage { session.phase = .running }
            if session.kind == .outside, session.vm == nil, !discovering(session) { discover(session, port: port(of: origin)) }
            if session.kind == .outside, session.name == origin, let title = probe.title { session.name = title }
        } else {
            let name = probe.title ?? URL(string: origin)?.host ?? origin
            let session = FlutterSession(kind: .outside, name: name, phase: .connecting)
            session.origin = origin
            session.onChange = { [weak self] in self?.refreshBars() }
            session.reloadCount = { [weak self] in await self?.reloadCount(origin: origin) }
            sessions.append(session)
            discover(session, port: port(of: origin))
        }
        refreshBars()
    }

    func pageClosed(_ id: PageID) { forget(id) }

    private func forget(_ id: PageID) {
        probes.removeValue(forKey: id)?.cancel()
        if consoles.removeValue(forKey: id) != nil, let browser = app.pool.existing(id) { browser.devToolsEventHandler = nil }
        guard let state = pages.removeValue(forKey: id) else { refreshBars(); return }
        // A run started outside Lintel is let go once none of its pages is left.
        if !pages.values.contains(where: { $0.origin == state.origin }),
           let i = sessions.firstIndex(where: { $0.origin == state.origin && $0.kind == .outside }) {
            let session = sessions.remove(at: i)
            discoveries.removeValue(forKey: session.id)?.cancel()
            session.end()
        }
        refreshBars()
    }

    /// The page's console, through its own DevTools protocol session. Turning the Runtime domain on also
    /// hands over what the page logged before.
    private func readConsole(of id: PageID, browser: PCEFBrowser) {
        guard consoles[id] != ObjectIdentifier(browser) else { return }
        consoles[id] = ObjectIdentifier(browser)
        browser.devToolsEventHandler = { [weak self] method, params in
            MainActor.assumeIsolated { self?.consoleEvent(page: id, method: method, params: params) }
        }
        browser.callDevToolsMethod("Runtime.enable", params: nil, timeout: 10) { _, _ in }
    }

    private func consoleEvent(page: PageID, method: String, params: [AnyHashable: Any]) {
        guard let (text, level) = FlutterConsole.line(method: method, params: params as? [String: Any] ?? [:]),
              let session = session(forPage: page) else { return }
        session.appendConsole(text, level: level)
    }

    /// The session behind a page: Lintel's run for its address, or the one found for it.
    func session(forPage id: PageID) -> FlutterSession? {
        guard let url = app.store.page(id)?.url ?? app.pool.existing(id).flatMap({ URL(string: $0.address) }),
              let origin = FlutterAddress.origin(url) else { return nil }
        if let run = lintelSession(origin: origin) { return run }
        guard pages[id] != nil else { return nil }
        return sessions.first { $0.origin == origin }
    }

    private func lintelSession(origin: String) -> FlutterSession? {
        sessions.first { $0.kind == .lintel && $0.origin == origin }
    }

    private func port(of origin: String) -> Int? { URL(string: origin).flatMap(FlutterAddress.port) }

    /// How many hot reloads a page of `origin` has taken, from DDC's module loader in the page.
    private func reloadCount(origin: String) async -> Int? {
        guard let page = pages.first(where: { $0.value.origin == origin })?.key, let browser = app.pool.existing(page) else { return nil }
        let value: Any? = await withCheckedContinuation { done in
            browser.evaluateJavaScript("self.dartDevEmbedder ? self.dartDevEmbedder.hotReloadGeneration : null") { done.resume(returning: $0) }
        }
        return (value as? NSNumber)?.intValue
    }

    // MARK: Runs started outside Lintel

    private func discovering(_ session: FlutterSession) -> Bool { discoveries[session.id] != nil }

    /// Looks for the `flutter run` serving `port`. DDS starts only once a page has connected, so it tries
    /// a few times.
    func discover(_ session: FlutterSession, port: Int?) {
        guard let port else { session.phase = .unreachable("It has no port."); return }
        discoveries[session.id]?.cancel()
        session.phase = .connecting
        discoveries[session.id] = Task { @MainActor [weak self, weak session] in
            var outcome: Result<FlutterDiscovery.Found, FlutterDiscovery.Failure> = .failure(.notFound)
            for attempt in 0..<6 {
                if attempt > 0 { try? await Task.sleep(for: .seconds(Double(attempt))) }
                if Task.isCancelled { return }
                outcome = await Task.detached { await FlutterDiscovery.find(port: port) }.value
                if case .success = outcome { break }
            }
            guard let self, let session, !Task.isCancelled else { return }
            switch outcome {
            case .success(let found):
                await session.connect(found)
            case .failure(.notFound):
                session.phase = .unreachable("Started outside Lintel, and no flutter run serves port \(port).")
                session.log.append("No `flutter run -d web-server` was found serving port \(port). Hot reload works for apps run that way "
                                   + "(in a terminal or an editor), or run it from Lintel: View ▸ Flutter ▸ Run Flutter App…", level: .warning)
            case .failure(.noAnswer):
                session.phase = .unreachable("Its flutter run didn't answer.")
            }
            self.discoveries[session.id] = nil
        }
    }

    // MARK: Lintel's own runs

    @objc func menuRun(_ sender: Any?) { chooseAndRun(in: app.keyWindowID) }

    func chooseAndRun(in window: WindowID?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Run"
        panel.message = "Choose a Flutter project. Lintel runs it on the web and opens it in a page."
        if let last = choices.lastProject { panel.directoryURL = URL(fileURLWithPath: last).deletingLastPathComponent() }
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.run(projectAt: url, in: window)
        }
    }

    /// Runs the project at `folder` with `flutter run --machine -d web-server` and opens it in `window`.
    @discardableResult
    func run(projectAt folder: URL, in window: WindowID?, askForSDK: Bool = true) -> FlutterSession? {
        let project: FlutterProject
        switch FlutterProject.read(folder) {
        case .success(let p): project = p
        case .failure(let problem):
            explain(problem, folder: folder)
            return nil
        }
        updateChoices { $0.lastProject = folder.path }
        // Already running: show it.
        if let running = sessions.first(where: { $0.kind == .lintel && $0.project?.directory == project.directory && $0.isRunningProcess }) {
            running.window = window ?? running.window
            openPage(for: running)
            return running
        }
        guard let command = flutterCommand(for: project) else {
            if askForSDK { chooseSDK { [weak self] in self?.run(projectAt: folder, in: window, askForSDK: false) } }
            else { alert("Lintel couldn't find Flutter.", "Install Flutter, or choose its folder when asked.") }
            return nil
        }
        // Running it again keeps its log and its address.
        let session = sessions.first { $0.kind == .lintel && $0.project?.directory == project.directory }
            ?? FlutterSession(kind: .lintel, name: project.name, phase: .starting("Starting…"))
        if !sessions.contains(where: { $0 === session }) { sessions.append(session) }
        session.window = window
        session.name = project.name
        session.onURL = { [weak self] in self?.openPage(for: $0) }
        session.onChange = { [weak self] in self?.refreshBars() }
        if !session.log.lines.isEmpty { session.log.append("Run again", level: .tool) }
        let port = session.url.flatMap(FlutterAddress.port)
        session.start(FlutterRun(command: command, project: project, port: port))
        if let window { bars[window, default: FlutterBarState()].minimised = false }
        refreshBars()
        return session
    }

    /// Opens (or reloads) the page for a run once flutter serves it.
    private func openPage(for session: FlutterSession) {
        guard let url = session.url, let origin = session.origin else { return }
        let window = session.window.flatMap { app.store.window($0) != nil ? $0 : nil } ?? app.keyWindowID
        guard let window, let state = app.store.window(window) else { return }
        if let page = state.allSites.flatMap(\.pages).first(where: { FlutterAddress.origin($0.url) == origin }) {
            app.store.select(page.id, in: window)
            app.store.navigate(page.id, to: url)
        } else {
            app.store.openPage(url: url, in: window, select: true)
        }
        refreshBars()
    }

    private func flutterCommand(for project: FlutterProject) -> URL? {
        let fm = FileManager.default
        return FlutterSDK.candidates(project: project.directory, remembered: choices.sdk,
                                     environment: ProcessInfo.processInfo.environment, home: fm.homeDirectoryForCurrentUser)
            .first { fm.isExecutableFile(atPath: $0.path) }
    }

    private func chooseSDK(then: @escaping () -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Use This Flutter"
        panel.message = "Lintel couldn't find Flutter. Choose the Flutter SDK folder (the one with bin/flutter in it)."
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            let command = FlutterSDK.command(inChosen: url)
            guard FileManager.default.isExecutableFile(atPath: command.path) else {
                self?.alert("That folder has no Flutter in it.", "Choose the folder that has bin/flutter inside.")
                return
            }
            self?.updateChoices { $0.sdk = command.path }
            then()
        }
    }

    private func explain(_ problem: FlutterProject.Problem, folder: URL) {
        switch problem {
        case .noPubspec:
            alert("That isn't a Flutter project.", "\(folder.lastPathComponent) has no pubspec.yaml. Choose the project's own folder.")
        case .notFlutter:
            alert("That isn't a Flutter project.", "\(folder.lastPathComponent) is a Dart package that doesn't use Flutter.")
        case .noWeb(let name):
            alert("\(name) isn't set up for the web.",
                  "Add web support once, in a terminal in its folder:\n\nflutter create --platforms web .\n\nThen run it again.")
        }
    }

    private func alert(_ message: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        if let window = app.keyController?.window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }

    // MARK: Remembered choices

    var choices: FlutterChoices {
        if let choicesCache { return choicesCache }
        let loaded = (try? Data(contentsOf: choicesFile)).flatMap { try? JSONDecoder().decode(FlutterChoices.self, from: $0) } ?? FlutterChoices()
        choicesCache = loaded
        return loaded
    }

    private var choicesFile: URL { app.storageDirectory.appendingPathComponent("flutter.json") }

    private func updateChoices(_ change: (inout FlutterChoices) -> Void) {
        var value = choices
        change(&value)
        guard value != choices else { return }
        choicesCache = value
        if let data = try? JSONEncoder().encode(value) { try? data.write(to: choicesFile, options: .atomic) }
    }

    // MARK: Actions (the bar and the menu)

    /// The session the key window's bar shows, with the window.
    var current: (FlutterSession, WindowID)? {
        guard let window = app.keyWindowID, let session = session(bars[window]?.target?.session) else { return nil }
        return (session, window)
    }

    func toggleLogs(in window: WindowID) {
        var state = bars[window, default: FlutterBarState()]
        state.logsOpen.toggle()
        state.minimised = false
        bars[window] = state
        if state.logsOpen, let session = session(state.target?.session) { session.seenErrors = session.log.errorCount }
    }

    func openDevTools(for session: FlutterSession, in window: WindowID) {
        guard let url = session.devTools, let state = app.store.window(window) else { return }
        let appPage = bars[window]?.target?.page
        let pages = state.allSites.flatMap(\.pages)
        let devPage = pages.first(where: { $0.url.absoluteString.hasPrefix(url.absoluteString.components(separatedBy: "?").first ?? "") })?.id
            ?? app.store.openPage(url: url, in: window, select: appPage == nil, opener: appPage)
        if let appPage, appPage != devPage { app.store.split(appPage, with: devPage, in: window) }
    }

    @objc func menuHotReload(_ sender: Any?) { current?.0.reload(full: false) }
    @objc func menuHotRestart(_ sender: Any?) { current?.0.reload(full: true) }
    @objc func menuStop(_ sender: Any?) { current?.0.stop() }
    @objc func menuLogs(_ sender: Any?) { if let (_, window) = current { toggleLogs(in: window) } }
    @objc func menuDevTools(_ sender: Any?) { if let (session, window) = current { openDevTools(for: session, in: window) } }
    @objc func menuShowBar(_ sender: Any?) {
        guard let window = app.keyWindowID else { return }
        bars[window, default: FlutterBarState()].minimised.toggle()
    }

    /// View ▸ Flutter.
    func menuItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Flutter", action: nil, keyEquivalent: "")
        let menu = NSMenu(title: "Flutter")
        func add(_ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = [.command]) {
            let entry = NSMenuItem(title: title, action: action, keyEquivalent: key)
            entry.keyEquivalentModifierMask = modifiers
            entry.target = self
            menu.addItem(entry)
        }
        add("Run Flutter App…", #selector(menuRun(_:)))
        menu.addItem(.separator())
        add("Hot Reload", #selector(menuHotReload(_:)), "r", [.command, .option])
        // A capital letter is AppKit's way of saying Shift: ⇧⌥⌘R.
        add("Hot Restart", #selector(menuHotRestart(_:)), "R", [.command, .option])
        add("Show Flutter Log", #selector(menuLogs(_:)))
        add("Open Flutter DevTools", #selector(menuDevTools(_:)))
        add("Stop Flutter App", #selector(menuStop(_:)))
        menu.addItem(.separator())
        add("Show Flutter Bar", #selector(menuShowBar(_:)))
        item.submenu = menu
        return item
    }

    /// Stops Lintel's runs (Lintel is quitting).
    func terminateAll() {
        for task in discoveries.values { task.cancel() }
        for session in sessions { session.end() }
    }

    // MARK: Bars

    /// Re-places every window's bar (pages, sessions or windows changed).
    func refreshBars() {
        for controller in app.allControllers { layoutBar(in: controller) }
    }

    /// The bar for what `controller` shows now: the first shown page with a session, or a run started from
    /// this window that has no page yet.
    func target(for controller: BrowserWindowController) -> FlutterBarTarget? {
        guard !controller.chrome.chromeHidden else { return nil }
        for id in controller.shown { if let session = session(forPage: id) { return FlutterBarTarget(session: session.id, page: id) } }
        if let pending = sessions.first(where: { $0.kind == .lintel && $0.window == controller.windowID && $0.origin == nil && !$0.isStopped }) {
            return FlutterBarTarget(session: pending.id, page: nil)
        }
        return nil
    }
}

extension FlutterController: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let session = current?.0
        switch item.action {
        case #selector(menuRun(_:)): return true
        case #selector(menuHotReload(_:)), #selector(menuHotRestart(_:)): return session?.canReload == true
        case #selector(menuStop(_:)): return session?.isRunningProcess == true
        case #selector(menuLogs(_:)):
            item.title = current.flatMap { bars[$0.1]?.logsOpen } == true ? "Hide Flutter Log" : "Show Flutter Log"
            return session != nil
        case #selector(menuDevTools(_:)): return session?.devTools != nil
        case #selector(menuShowBar(_:)):
            item.title = current.flatMap { bars[$0.1]?.minimised } == true ? "Show Flutter Bar" : "Shrink Flutter Bar"
            return session != nil
        default: return true
        }
    }
}
