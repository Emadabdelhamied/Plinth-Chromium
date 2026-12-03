import Foundation

// The pure side of the Flutter bar: what `flutter run --machine` says, which pages are Flutter apps
// being developed on this Mac, where their VM service is, and the log they write. No AppKit, no
// network: FlutterController and its helpers do the talking, and the tests check these.

// MARK: - flutter run --machine

/// One thing `flutter run --machine` said. It writes JSON lines (`[{…}]`) mixed with plain text lines.
enum FlutterDaemonEvent: Equatable {
    case connected(pid: Int)
    /// The app is being built. `directory` is the project's folder.
    case appStarting(appID: String, directory: String, supportsRestart: Bool, mode: String)
    /// The address the app is served at (web-server device: nothing opens it but us).
    case webLaunchURL(URL)
    case started
    /// The VM service, once a browser has connected.
    case debugPort(wsURI: URL)
    case devTools(URL)
    case log(String, isError: Bool)
    /// A long step ("Compiling…"). `message` is nil when it finished.
    case progress(id: String, message: String?, finished: Bool)
    case toolMessage(level: String, message: String)
    case stopped(error: String?)
    /// The answer to a command Lintel sent. `code` 0 is success.
    case response(id: Int, code: Int, message: String?)
    /// A line that isn't JSON (the tool's own status text).
    case text(String)
}

enum FlutterDaemon {
    /// The events in one line of output (one line can carry a list).
    static func parse(_ line: String) -> [FlutterDaemonEvent] {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        guard trimmed.hasPrefix("[{"), trimmed.hasSuffix("}]"),
              let data = trimmed.data(using: .utf8),
              let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]]
        else { return [.text(trimmed)] }
        return list.compactMap(event)
    }

    private static func event(_ object: [String: Any]) -> FlutterDaemonEvent? {
        if let id = object["id"] as? Int {
            if let error = object["error"] {
                let message = (error as? [String: Any])?["message"] as? String ?? (error as? String) ?? "\(error)"
                return .response(id: id, code: 1, message: message)
            }
            let result = object["result"] as? [String: Any]
            let code = result?["code"] as? Int ?? 0
            let message = (result?["message"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return .response(id: id, code: code, message: message)
        }
        guard let name = object["event"] as? String else { return nil }
        let p = object["params"] as? [String: Any] ?? [:]
        switch name {
        case "daemon.connected":
            return .connected(pid: p["pid"] as? Int ?? 0)
        case "app.start":
            return .appStarting(appID: p["appId"] as? String ?? "", directory: p["directory"] as? String ?? "",
                                supportsRestart: p["supportsRestart"] as? Bool ?? false, mode: p["mode"] as? String ?? "")
        case "app.webLaunchUrl":
            return (p["url"] as? String).flatMap(URL.init(string:)).map { .webLaunchURL($0) }
        case "app.started":
            return .started
        case "app.debugPort":
            return (p["wsUri"] as? String).flatMap(URL.init(string:)).map { .debugPort(wsURI: $0) }
        case "app.devTools":
            return (p["uri"] as? String).flatMap(URL.init(string:)).map { .devTools($0) }
        case "app.log":
            return .log(p["log"] as? String ?? "", isError: p["error"] as? Bool ?? false)
        case "app.progress":
            return .progress(id: p["id"] as? String ?? "", message: p["message"] as? String,
                             finished: p["finished"] as? Bool ?? false)
        case "daemon.logMessage":
            return .toolMessage(level: p["level"] as? String ?? "status", message: p["message"] as? String ?? "")
        case "app.stop":
            return .stopped(error: p["error"] as? String)
        default:
            return nil
        }
    }

    /// One command for the tool's standard input, as a line.
    static func command(id: Int, method: String, params: [String: Any]) -> Data {
        let object: [String: Any] = ["id": id, "method": method, "params": params]
        let json = (try? JSONSerialization.data(withJSONObject: [object], options: [.sortedKeys])) ?? Data("[]".utf8)
        return json + Data("\n".utf8)
    }

    static func restart(id: Int, appID: String, full: Bool) -> Data {
        command(id: id, method: "app.restart", params: ["appId": appID, "fullRestart": full, "pause": false, "reason": "manual"])
    }

    static func stop(id: Int, appID: String) -> Data {
        command(id: id, method: "app.stop", params: ["appId": appID])
    }

    /// What Lintel runs: the web-server device, so the app runs in Lintel's own page (any browser can hold
    /// it; hot reload and restart reach it over DWDS's WebSocket). Bound to localhost only.
    static func runArguments(port: Int?) -> [String] {
        var args = ["run", "--machine", "-d", "web-server", "--web-hostname", "localhost"]
        if let port { args += ["--web-port", String(port)] }
        return args
    }
}

// MARK: - Pages

/// Pages the bar looks at: those served from this Mac.
enum FlutterAddress {
    static func isLocal(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host(percentEncoded: false)?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        else { return false }
        if host == "localhost" || host.hasSuffix(".localhost") || host == "::1" || host == "0.0.0.0" { return true }
        let parts = host.split(separator: ".")
        return parts.count == 4 && parts[0] == "127" && parts.allSatisfy { UInt8($0) != nil }
    }

    /// Scheme, host and port: pages of one app share it. Nil for anything but http(s).
    static func origin(_ url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host(percentEncoded: false)?.lowercased() else { return nil }
        let port = url.port ?? (scheme == "https" ? 443 : 80)
        let shownHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        return "\(scheme)://\(shownHost):\(port)"
    }

    static func port(_ url: URL) -> Int? {
        guard let scheme = url.scheme?.lowercased() else { return nil }
        return url.port ?? (scheme == "https" ? 443 : scheme == "http" ? 80 : nil)
    }
}

/// What the bar learns from a page: whether it is a Flutter app, and whether it is a debug build that
/// `flutter run` serves (DWDS puts its globals on the page), which is what hot reload needs.
struct FlutterPageProbe: Equatable {
    var isDebug: Bool
    var renderer: String?
    var title: String?

    /// Run in the page's main frame. Nil when it isn't a Flutter app (yet: Flutter starts after load).
    static let script = """
    (() => {
      const f = window._flutter;
      const view = document.querySelector('flutter-view, flt-glass-pane, flt-scene-host');
      if (!f && !view && !window.$isFlutterApp) return null;
      const build = f && f.buildConfig && f.buildConfig.builds && f.buildConfig.builds[0];
      return {
        debug: !!(window.$dartAppId || window.$dwdsVersion),
        renderer: (build && build.renderer) || (build && build.compileTarget) || '',
        title: document.title || ''
      };
    })()
    """

    init(isDebug: Bool, renderer: String? = nil, title: String? = nil) {
        self.isDebug = isDebug
        self.renderer = renderer
        self.title = title
    }

    /// From what `script` returned (Foundation objects), or nil.
    init?(_ value: Any?) {
        guard let object = value as? [String: Any] else { return nil }
        isDebug = (object["debug"] as? Bool) ?? ((object["debug"] as? NSNumber)?.boolValue ?? false)
        renderer = (object["renderer"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        title = (object["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }
}

// MARK: - The VM service

enum FlutterVMServiceAddress {
    /// The Dart Development Service's address from the 403 DWDS answers when DDS has taken over its
    /// VM service ("… can be found at http://127.0.0.1:1234/abc=/."; the address can repeat).
    static func ddsAddress(inRefusal text: String) -> URL? {
        guard let range = text.range(of: #"https?://[A-Za-z0-9.\-\[\]:]+/[A-Za-z0-9_\-+=%]+/"#, options: .regularExpression) else {
            return nil
        }
        return URL(string: String(text[range]))
    }

    /// The WebSocket address of a VM service given as http (`http://h:p/token=/`) or ws.
    static func webSocket(_ url: URL) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false), let scheme = parts.scheme?.lowercased() else {
            return nil
        }
        switch scheme {
        case "ws", "wss": return url
        case "http": parts.scheme = "ws"
        case "https": parts.scheme = "wss"
        default: return nil
        }
        var path = parts.path
        if !path.hasSuffix("/") { path += "/" }
        parts.path = path + "ws"
        return parts.url
    }

    /// The http address of a VM service given as ws (`ws://h:p/token=/ws`) or http.
    static func http(_ url: URL) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false), let scheme = parts.scheme?.lowercased() else {
            return nil
        }
        switch scheme {
        case "http", "https": return url
        case "ws": parts.scheme = "http"
        case "wss": parts.scheme = "https"
        default: return nil
        }
        if parts.path.hasSuffix("/ws") { parts.path = String(parts.path.dropLast(2)) }
        return parts.url
    }

    /// DevTools as DDS serves it, connected to the service at `ws`.
    static func devTools(forWebSocket ws: URL) -> URL? {
        guard let base = http(ws) else { return nil }
        var parts = URLComponents(url: base, resolvingAgainstBaseURL: false)
        let path = parts?.path ?? "/"
        parts?.path = (path.hasSuffix("/") ? path : path + "/") + "devtools/"
        parts?.queryItems = [URLQueryItem(name: "uri", value: ws.absoluteString)]
        return parts?.url
    }

    /// The VM service DDS was started for: `--vm-service-uri=<address>` among its arguments.
    static func ddsTarget(arguments: [String]) -> URL? {
        guard arguments.contains(where: { $0.contains("dds") || $0 == "development-service" }) else { return nil }
        for (i, arg) in arguments.enumerated() {
            if arg.hasPrefix("--vm-service-uri=") { return URL(string: String(arg.dropFirst("--vm-service-uri=".count))) }
            if arg == "--vm-service-uri", i + 1 < arguments.count { return URL(string: arguments[i + 1]) }
        }
        return nil
    }

    /// Whether a process is `flutter` itself (flutter_tools), and which device it runs on.
    static func flutterDevice(arguments: [String]) -> String? {
        guard arguments.contains(where: { $0.hasSuffix("flutter_tools.snapshot") || $0.hasSuffix("flutter_tools.dart") }) else {
            return nil
        }
        for (i, arg) in arguments.enumerated() {
            if (arg == "-d" || arg == "--device-id"), i + 1 < arguments.count { return arguments[i + 1] }
            if arg.hasPrefix("--device-id=") { return String(arg.dropFirst("--device-id=".count)) }
            if arg.hasPrefix("-d"), arg.count > 2 { return String(arg.dropFirst(2)) }
        }
        return ""
    }
}

/// The arguments in a `KERN_PROCARGS2` buffer: argc, the executable path, padding, then argc strings.
enum ProcessArguments {
    static func parse(_ bytes: [UInt8]) -> [String]? {
        guard bytes.count > 4 else { return nil }
        let argc = Int(bytes[0]) | Int(bytes[1]) << 8 | Int(bytes[2]) << 16 | Int(bytes[3]) << 24
        var i = 4
        while i < bytes.count, bytes[i] != 0 { i += 1 }      // the executable path
        while i < bytes.count, bytes[i] == 0 { i += 1 }      // padding
        var args: [String] = []
        while args.count < argc, i < bytes.count {
            let start = i
            while i < bytes.count, bytes[i] != 0 { i += 1 }
            args.append(String(decoding: bytes[start..<i], as: UTF8.self))
            i += 1
        }
        return args
    }
}

// MARK: - Projects

/// A Flutter project folder, as far as running it on the web goes.
struct FlutterProject: Equatable {
    enum Problem: Error, Equatable {
        case noPubspec
        case notFlutter
        case noWeb(name: String)
    }

    var directory: URL
    var name: String

    static func read(_ directory: URL, fileManager: FileManager = .default) -> Result<FlutterProject, Problem> {
        let pubspec = directory.appendingPathComponent("pubspec.yaml")
        guard let text = try? String(contentsOf: pubspec, encoding: .utf8) else { return .failure(.noPubspec) }
        guard usesFlutter(pubspec: text) else { return .failure(.notFlutter) }
        let name = packageName(pubspec: text) ?? directory.lastPathComponent
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: directory.appendingPathComponent("web").path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return .failure(.noWeb(name: name)) }
        return .success(FlutterProject(directory: directory, name: name))
    }

    /// The top-level `name:`.
    static func packageName(pubspec: String) -> String? {
        for line in pubspec.split(separator: "\n", omittingEmptySubsequences: false) where line.hasPrefix("name:") {
            let value = line.dropFirst("name:".count).trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            if !value.isEmpty { return value }
        }
        return nil
    }

    /// Whether it depends on the Flutter SDK (`sdk: flutter`).
    static func usesFlutter(pubspec: String) -> Bool {
        pubspec.split(separator: "\n").contains { line in
            let compact = line.replacingOccurrences(of: " ", with: "")
            return !compact.hasPrefix("#") && compact.hasPrefix("sdk:flutter")
        }
    }
}

/// Where the `flutter` command may be, best first. A Mac app gets no shell PATH, so the usual places
/// are tried too.
enum FlutterSDK {
    static func candidates(project: URL?, remembered: String?, environment: [String: String], home: URL) -> [URL] {
        var list: [URL] = []
        if let remembered, !remembered.isEmpty { list.append(URL(fileURLWithPath: remembered)) }
        if let project { list.append(project.appendingPathComponent(".fvm/flutter_sdk/bin/flutter")) }
        if let root = environment["FLUTTER_ROOT"], !root.isEmpty { list.append(URL(fileURLWithPath: root).appendingPathComponent("bin/flutter")) }
        for folder in (environment["PATH"] ?? "").split(separator: ":") where !folder.isEmpty {
            list.append(URL(fileURLWithPath: String(folder)).appendingPathComponent("flutter"))
        }
        for path in ["flutter", "development/flutter", "Developer/flutter", "dev/flutter", "src/flutter", "sdks/flutter",
                     "tools/flutter", "Library/flutter", "fvm/default", ".puro/envs/stable/flutter"] {
            list.append(home.appendingPathComponent(path).appendingPathComponent("bin/flutter"))
        }
        for path in ["/opt/homebrew/bin/flutter", "/usr/local/bin/flutter", "/opt/flutter/bin/flutter", "/usr/local/flutter/bin/flutter"] {
            list.append(URL(fileURLWithPath: path))
        }
        var seen = Set<String>()
        return list.filter { seen.insert($0.standardizedFileURL.path).inserted }
    }

    /// The `flutter` command inside a folder the person chose: the SDK itself, its bin folder, or the command.
    static func command(inChosen url: URL) -> URL {
        if url.lastPathComponent == "flutter", !url.hasDirectoryPath { return url }
        if url.lastPathComponent == "bin" { return url.appendingPathComponent("flutter") }
        return url.appendingPathComponent("bin/flutter")
    }

    /// PATH for the tool: its own bin first, then the system's and Homebrew's (it needs git).
    static func path(for command: URL, inherited: String?) -> String {
        var folders = [command.deletingLastPathComponent().path]
        folders += (inherited ?? "").split(separator: ":").map(String.init)
        folders += ["/usr/bin", "/bin", "/usr/sbin", "/sbin", "/opt/homebrew/bin", "/usr/local/bin"]
        var seen = Set<String>()
        return folders.filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: ":")
    }
}

// MARK: - The log

struct FlutterLogLine: Identifiable, Equatable {
    enum Level: String, Equatable {
        case info, warning, error
        /// From `flutter` itself rather than the app.
        case tool
    }

    let id: Int
    let date: Date
    let level: Level
    let text: String
    /// A new problem, counted in the bar's badge.
    var counts = false
}

/// The bar's log: the app's console and what `flutter` says, newest last, capped.
struct FlutterLog: Equatable {
    private(set) var lines: [FlutterLogLine] = []
    private(set) var errorCount = 0
    private var nextID = 0
    let limit: Int

    init(limit: Int = 1500) { self.limit = limit }

    /// `counts` says whether the line is a new problem for the error count. By default an error line counts
    /// unless it carries on from an error line just before (one compile error prints several).
    mutating func append(_ text: String, level: FlutterLogLine.Level, counts: Bool? = nil, date: Date = Date()) {
        let clean = text.trimmingCharacters(in: .newlines)
        guard !clean.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        let carriesOn = lines.last?.level == .error
        lines.append(FlutterLogLine(id: nextID, date: date, level: level, text: clean, counts: counts ?? (level == .error && !carriesOn)))
        nextID += 1
        if lines[lines.count - 1].counts { errorCount += 1 }
        if lines.count > limit {
            let dropped = lines.prefix(lines.count - limit)
            errorCount -= dropped.filter(\.counts).count
            lines.removeFirst(dropped.count)
        }
    }

    mutating func clear() {
        lines.removeAll()
        errorCount = 0
    }

    /// The whole log as plain text, for copying.
    var text: String {
        lines.map { line in
            let mark = switch line.level {
            case .info: ""
            case .warning: "[warning] "
            case .error: "[error] "
            case .tool: "[flutter] "
            }
            return mark + line.text
        }.joined(separator: "\n")
    }
}

/// Lines for the log from the page's console (DevTools protocol events).
enum FlutterConsole {
    /// `Runtime.consoleAPICalled` or `Runtime.exceptionThrown`, as a log line; nil for anything else.
    static func line(method: String, params: [String: Any]) -> (String, FlutterLogLine.Level)? {
        switch method {
        case "Runtime.consoleAPICalled":
            let type = params["type"] as? String ?? "log"
            guard type != "clear", type != "startGroup", type != "endGroup", type != "startGroupCollapsed" else { return nil }
            let args = params["args"] as? [[String: Any]] ?? []
            let text = render(args)
            let level: FlutterLogLine.Level = switch type {
            case "error", "assert": .error
            case "warning": .warning
            default: .info
            }
            return text.isEmpty ? nil : (text, level)
        case "Runtime.exceptionThrown":
            let details = params["exceptionDetails"] as? [String: Any] ?? [:]
            let exception = details["exception"] as? [String: Any]
            let text = exception?["description"] as? String ?? details["text"] as? String ?? "Uncaught exception"
            return (text, .error)
        default:
            return nil
        }
    }

    /// Console arguments as text. `%c` styling and the style strings that go with it are dropped.
    static func render(_ args: [[String: Any]]) -> String {
        var parts = args.map(describe)
        if let first = parts.first, first.contains("%c") {
            let styles = first.components(separatedBy: "%c").count - 1
            parts[0] = first.replacingOccurrences(of: "%c", with: "")
            parts.removeSubrange(1..<min(parts.count, 1 + styles))
        }
        return parts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func describe(_ arg: [String: Any]) -> String {
        if let string = arg["value"] as? String { return string }
        if let number = arg["value"] as? NSNumber {
            return arg["type"] as? String == "boolean" ? (number.boolValue ? "true" : "false") : number.stringValue
        }
        if arg["subtype"] as? String == "null" { return "null" }
        if arg["type"] as? String == "undefined" { return "undefined" }
        if let unserializable = arg["unserializableValue"] as? String { return unserializable }
        return arg["description"] as? String ?? arg["type"] as? String ?? ""
    }
}

/// Flutter prints an error as a block of console lines: "══╡ EXCEPTION CAUGHT BY WIDGETS LIBRARY ╞═══…", the
/// details and stack, then a closing rule of "═". Later errors print one line, "Another exception was thrown: …".
struct FlutterErrorBlocks: Equatable {
    private(set) var inside = false

    /// The level a console line gets, and whether it starts a problem.
    mutating func classify(_ text: String, level: FlutterLogLine.Level) -> (FlutterLogLine.Level, startsProblem: Bool) {
        let line = text.trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("══╡") {
            inside = true
            return (.error, true)
        }
        if inside {
            if !line.isEmpty, line.allSatisfy({ $0 == "═" }) { inside = false }
            return (.error, false)
        }
        if line.hasPrefix("Another exception was thrown:") { return (.error, true) }
        return (level, level == .error)
    }
}

/// flutter's own lines the log leaves out: true elsewhere, wrong in Lintel.
enum FlutterToolNoise {
    static func isNoise(_ line: String) -> Bool {
        // Hot reload reaches Lintel's page over DWDS's WebSocket: no extension is needed.
        line.hasPrefix("The web-server device requires the Dart Debug Chrome extension")
    }

    /// flutter repeats this progress line on every reload; it means something only while starting.
    static func isStartupOnly(_ line: String) -> Bool {
        line.hasPrefix("Waiting for connection from debug service")
    }
}

/// Short descriptions for the bar.
enum FlutterText {
    /// "Reloaded in 312 ms" from flutter's own "Reloaded application in 312ms." and the like.
    static func timing(fromToolLine line: String) -> String? {
        let lower = line.lowercased()
        let verb = lower.hasPrefix("reloaded") ? "Reloaded" : lower.hasPrefix("restarted") ? "Restarted" : nil
        guard let verb, let range = line.range(of: #"[0-9][0-9,.]*\s*m?s"#, options: .regularExpression) else { return nil }
        let amount = line[range].replacingOccurrences(of: " ", with: "")
        let number = amount.hasSuffix("ms") ? String(amount.dropLast(2)) + " ms" : String(amount.dropLast()) + " s"
        return "\(verb) in \(number)"
    }
}
