import Foundation
import Observation
import PlinthModel

/// One Flutter web app being developed: started by Lintel (`flutter run --machine`, which Lintel drives
/// through its standard input), or started outside Lintel and reached through its VM service. Either way
/// it hot reloads, hot restarts and keeps a log.
@MainActor
@Observable
final class FlutterSession: Identifiable {
    enum Kind: Equatable {
        /// Lintel runs `flutter run` for it.
        case lintel
        /// Someone ran `flutter run` in a terminal or an editor.
        case outside
    }

    enum Phase: Equatable {
        /// Lintel's run is building; the text says what it is doing.
        case starting(String)
        /// Served, but no page has connected to flutter yet.
        case waitingForPage
        /// Looking for the `flutter run` behind a page started outside Lintel.
        case connecting
        case running
        case busy(String)
        /// Started outside Lintel and its `flutter run` can't be reached: why.
        case unreachable(String)
        case stopped(String?)
    }

    let id = UUID()
    let kind: Kind
    var name: String
    /// Scheme, host and port of its pages (`FlutterAddress.origin`); nil until Lintel's run says where.
    var origin: String?
    var url: URL?
    var project: FlutterProject?
    /// The window a run started from: its page opens there.
    var window: WindowID?
    var phase: Phase
    /// What the last hot reload or restart did ("Reloaded in 312 ms"), or why it failed.
    var result: String?
    var resultIsError = false
    var log = FlutterLog()
    /// Errors already seen with the log open.
    var seenErrors = 0
    var devTools: URL?
    /// Started outside Lintel on a device other than web-server: reloads reach flutter's own browser window.
    var otherDevice: String?

    @ObservationIgnored var run: FlutterRun?
    @ObservationIgnored var vm: FlutterVMService?
    /// flutter's own "Reloaded application in …" line, kept to say how long it took.
    @ObservationIgnored private var lastTiming: String?
    /// How many hot reloads the app's page has taken (DDC's `hotReloadGeneration`), or nil when it can't say.
    @ObservationIgnored var reloadCount: (() async -> Int?)?
    @ObservationIgnored private var progressMessages: [String: String] = [:]
    @ObservationIgnored private var errorBlocks = FlutterErrorBlocks()
    /// The page's address is known: Lintel opens it (FlutterController).
    @ObservationIgnored var onURL: ((FlutterSession) -> Void)?
    /// Anything the bar's position depends on changed (a page to show, or none).
    @ObservationIgnored var onChange: (() -> Void)?

    init(kind: Kind, name: String, phase: Phase) {
        self.kind = kind
        self.name = name
        self.phase = phase
    }

    var unreadErrors: Int { max(0, log.errorCount - seenErrors) }

    /// A line from the page's console.
    func appendConsole(_ text: String, level: FlutterLogLine.Level) {
        let (level, starts) = errorBlocks.classify(text, level: level)
        log.append(text, level: level, counts: starts)
    }
    var canReload: Bool { phase == .running }
    var isBusy: Bool { if case .busy = phase { true } else { false } }
    var isStopped: Bool { if case .stopped = phase { true } else { false } }
    var isRunningProcess: Bool { run?.isRunning == true }

    // MARK: Lintel's run

    func start(_ run: FlutterRun) {
        self.run?.terminate()
        self.run = run
        project = run.project
        phase = .starting("Starting flutter…")
        result = nil
        resultIsError = false
        progressMessages = [:]
        run.onEvent = { [weak self] event in self?.handle(event) }
        run.onExit = { [weak self] status in
            guard let self else { return }
            if !self.isStopped { self.phase = .stopped(status == 0 ? nil : "flutter ended (exit \(status)).") }
            self.run = nil
            self.onChange?()
        }
        do {
            try run.start()
            log.append("flutter run in \(run.project.directory.path)", level: .tool)
        } catch {
            phase = .stopped("Couldn't start flutter: \(error.localizedDescription)")
            log.append("Couldn't start \(run.command.path): \(error.localizedDescription)", level: .error)
            self.run = nil
        }
    }

    private func handle(_ event: FlutterDaemonEvent) {
        switch event {
        case .connected:
            break
        case .appStarting(_, _, _, let mode):
            if case .starting = phase { phase = .starting("Building (\(mode))…") }
        case .progress(let id, let message, let finished):
            if let message {
                progressMessages[id] = message
                let starting = { if case .starting = self.phase { return true } else { return false } }()
                if starting || !FlutterToolNoise.isStartupOnly(message) { log.append(message, level: .tool) }
            }
            if case .starting = phase, !finished, let message { phase = .starting(message) }
            if finished { progressMessages[id] = nil }
        case .webLaunchURL(let url):
            self.url = url
            origin = FlutterAddress.origin(url)
            log.append("Serving at \(url.absoluteString)", level: .tool)
            phase = .waitingForPage
            onURL?(self)
            onChange?()
        case .started:
            if case .starting = phase { phase = .waitingForPage }
        case .debugPort:
            if phase == .waitingForPage || { if case .starting = phase { return true } else { return false } }() { phase = .running }
        case .devTools(let url):
            devTools = url
        case .log(let text, let isError):
            if let timing = FlutterText.timing(fromToolLine: text) { lastTiming = timing }
            log.append(text, level: isError ? .error : .tool)
        case .toolMessage(let level, let message):
            log.append(message, level: level == "error" ? .error : level == "warning" ? .warning : .tool)
        case .text(let text):
            if let timing = FlutterText.timing(fromToolLine: text) { lastTiming = timing }
            if !FlutterToolNoise.isNoise(text) { log.append(text, level: .tool) }
        case .stopped(let error):
            phase = .stopped(error)
            if let error { log.append(error, level: .error) }
            onChange?()
        case .response:
            break
        }
    }

    // MARK: Reaching a run started outside Lintel

    func connect(_ found: FlutterDiscovery.Found) async {
        vm?.close()
        let vm = FlutterVMService(address: found.webSocket)
        self.vm = vm
        otherDevice = found.device.flatMap { $0 == "web-server" ? nil : $0 }
        if let directory = found.directory {
            let folder = URL(fileURLWithPath: directory, isDirectory: true)
            if case .success(let project) = FlutterProject.read(folder) { self.project = project; name = project.name }
            else if case .failure(.noWeb(let name)) = FlutterProject.read(folder) { self.name = name }
        }
        vm.onClose = { [weak self] in
            guard let self, self.vm === vm else { return }
            self.vm = nil
            self.phase = .stopped("flutter run ended.")
            self.log.append("flutter run ended.", level: .tool)
        }
        do {
            try await vm.connect()
            devTools = FlutterVMServiceAddress.devTools(forWebSocket: found.webSocket)
            phase = .running
            log.append("Connected to flutter run at \(found.webSocket.absoluteString)", level: .tool)
            if let device = otherDevice {
                log.append("This app runs with -d \(device): hot reload reaches flutter's own \(device) window, not this page. "
                           + "Run it with -d web-server to reload it here.", level: .warning)
            }
        } catch {
            vm.close()
            self.vm = nil
            phase = .unreachable("Couldn't talk to its flutter run.")
            log.append("Couldn't connect to \(found.webSocket.absoluteString): \(error)", level: .error)
        }
    }

    // MARK: Actions

    /// Hot reload (`full` false) or hot restart.
    func reload(full: Bool) {
        guard canReload else { return }
        phase = .busy(full ? "Restarting…" : "Reloading…")
        result = nil
        lastTiming = nil
        let started = Date()
        if let run {
            run.restart(full: full) { [weak self] code, message in
                guard let self else { return }
                if case .busy = self.phase { self.phase = .running }
                self.finish(ok: code == 0, full: full, started: started,
                            failure: message ?? "flutter couldn't \(full ? "restart" : "reload"). See the log.")
            }
        } else if let vm {
            Task { await reloadThroughService(vm, full: full, started: started) }
        } else {
            phase = .running
        }
    }

    /// Outside Lintel: flutter_tools' `reloadSources` recompiles and reloads; DWDS's `hotRestart` then
    /// restarts on the new code (flutter_tools offers no restart of its own on the web).
    private func reloadThroughService(_ vm: FlutterVMService, full: Bool, started: Date) async {
        defer { if case .busy = phase { phase = .running } }
        do {
            guard let isolate = try await vm.mainIsolateID() else {
                finish(ok: false, full: full, started: started, failure: "The app isn't connected to flutter. Reload the page.")
                return
            }
            let before = await reloadCount?()
            let reloadMethod = vm.services["reloadSources"] ?? "reloadSources"
            _ = try await vm.call(reloadMethod, ["isolateId": isolate], timeout: 120)
            // flutter_tools answers success even when the code didn't compile: the page's own count says
            // whether a reload landed (flutter waits for the page before answering; a moment more is allowed).
            var reloaded = before == nil
            for _ in 0..<5 where !reloaded {
                if let after = await reloadCount?(), let before, after > before { reloaded = true } else {
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
            guard reloaded else {
                finish(ok: false, full: full, started: started,
                       failure: full ? "The new code didn't compile or can't be reloaded, so there's nothing to restart on. "
                                       + "flutter's terminal says why (press R there to restart anyway)."
                                     : "Nothing was reloaded: flutter's terminal says why (a compile error, or a change that needs a hot restart).")
                return
            }
            if full {
                let restartMethod = vm.services["hotRestart"] ?? "hotRestart"
                _ = try await vm.call(restartMethod, [:], timeout: 120)
            }
            finish(ok: true, full: full, started: started, failure: "")
        } catch {
            finish(ok: false, full: full, started: started, failure: "\(error)")
        }
    }

    private func finish(ok: Bool, full: Bool, started: Date, failure: String) {
        if ok {
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            result = lastTiming ?? "\(full ? "Restarted" : "Reloaded") in \(ms) ms"
            resultIsError = false
            if run == nil { log.append(result ?? "", level: .tool) }
        } else {
            result = failure
            resultIsError = true
            log.append(failure, level: .error)
        }
    }

    func stop() {
        guard let run else { return }
        phase = .busy("Stopping…")
        run.stop()
    }

    /// Ends everything this session holds (Lintel quits, or its page went).
    func end() {
        run?.terminate()
        run = nil
        vm?.close()
        vm = nil
    }
}
