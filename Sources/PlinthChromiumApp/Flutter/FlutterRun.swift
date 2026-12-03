import Foundation

/// `flutter run --machine` for one project, started by Lintel: its output as daemon events, and commands
/// (hot reload, hot restart, stop) on its standard input. Ends when the tool ends; quitting Lintel stops it.
@MainActor
final class FlutterRun {
    let command: URL
    let project: FlutterProject
    let port: Int?
    /// Every event, on the main thread.
    var onEvent: ((FlutterDaemonEvent) -> Void)?
    /// The tool ended, with its exit status.
    var onExit: ((Int32) -> Void)?
    private(set) var appID: String?

    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let errors = Pipe()
    private var nextID = 1
    private var waiting: [Int: (Int, String?) -> Void] = [:]

    init(command: URL, project: FlutterProject, port: Int?) {
        self.command = command
        self.project = project
        self.port = port
    }

    var isRunning: Bool { process.isRunning }

    func start() throws {
        process.executableURL = command
        process.arguments = FlutterDaemon.runArguments(port: port)
        process.currentDirectoryURL = project.directory
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = FlutterSDK.path(for: command, inherited: environment["PATH"])
        // Lintel's own switches mean nothing to flutter.
        for key in environment.keys where key.hasPrefix("PLINTH_") { environment[key] = nil }
        process.environment = environment
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        readLines(from: output) { [weak self] line in
            for event in FlutterDaemon.parse(line) { self?.handle(event) }
        }
        readLines(from: errors) { [weak self] line in
            self?.onEvent?(.log(line, isError: true))
        }
        process.terminationHandler = { [weak self] process in
            let status = process.terminationStatus
            Task { @MainActor in
                guard let self else { return }
                for (_, done) in self.waiting { done(1, "flutter ended.") }
                self.waiting.removeAll()
                self.onExit?(status)
            }
        }
        try process.run()
    }

    /// Hot reload (`full` false) or hot restart. `done` gets flutter's code (0 is success) and message.
    func restart(full: Bool, done: @escaping (Int, String?) -> Void) {
        guard let appID, process.isRunning else { done(1, "The app isn't running."); return }
        send(FlutterDaemon.restart(id: take(done), appID: appID, full: full))
    }

    /// Asks flutter to stop the app, and ends the tool if it hasn't gone a few seconds later.
    func stop() {
        guard process.isRunning else { return }
        if let appID { send(FlutterDaemon.stop(id: take { _, _ in }, appID: appID)) }
        let process = self.process
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { if process.isRunning { process.terminate() } }
    }

    /// Ends the tool now (Lintel is quitting). flutter cleans up its compiler and DDS on SIGTERM.
    func terminate() {
        guard process.isRunning else { return }
        if let appID { send(FlutterDaemon.stop(id: take { _, _ in }, appID: appID)) }
        process.terminate()
    }

    private func take(_ done: @escaping (Int, String?) -> Void) -> Int {
        let id = nextID
        nextID += 1
        waiting[id] = done
        return id
    }

    private func send(_ data: Data) {
        try? input.fileHandleForWriting.write(contentsOf: data)
    }

    private func handle(_ event: FlutterDaemonEvent) {
        switch event {
        case .appStarting(let id, _, _, _):
            appID = id
        case .response(let id, let code, let message):
            waiting.removeValue(forKey: id)?(code, message)
            return
        default:
            break
        }
        onEvent?(event)
    }

    /// Calls `line` on the main thread for each line the pipe gives.
    private func readLines(from pipe: Pipe, _ line: @escaping @MainActor (String) -> Void) {
        let buffer = LineBuffer()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            let lines = buffer.append(data, flush: data.isEmpty)
            guard !lines.isEmpty else { return }
            Task { @MainActor in for text in lines { line(text) } }
        }
    }
}

/// Splits bytes into lines across reads.
private final class LineBuffer: @unchecked Sendable {
    private var pending = Data()
    private let lock = NSLock()

    func append(_ data: Data, flush: Bool) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        pending.append(data)
        var lines: [String] = []
        while let newline = pending.firstIndex(of: 0x0A) {
            lines.append(String(decoding: pending[pending.startIndex..<newline], as: UTF8.self))
            pending.removeSubrange(pending.startIndex...newline)
        }
        if flush, !pending.isEmpty {
            lines.append(String(decoding: pending, as: UTF8.self))
            pending.removeAll()
        }
        return lines
    }
}
