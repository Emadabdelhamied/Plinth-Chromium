import Foundation
import Testing
@testable import PlinthChromiumApp

@Suite struct FlutterDaemonTests {
    @Test func readsWhatFlutterRunMachineSays() {
        // Lines as flutter 3.41 writes them for `flutter run --machine -d web-server`.
        #expect(FlutterDaemon.parse(#"[{"event":"daemon.connected","params":{"version":"0.6.1","pid":23609}}]"#) == [.connected(pid: 23609)])
        #expect(FlutterDaemon.parse(#"[{"event":"app.start","params":{"appId":"85d1","deviceId":"web-server","directory":"/p/demo","supportsRestart":true,"launchMode":"run","mode":"debug"}}]"#)
            == [.appStarting(appID: "85d1", directory: "/p/demo", supportsRestart: true, mode: "debug")])
        #expect(FlutterDaemon.parse(#"[{"event":"app.webLaunchUrl","params":{"url":"http://localhost:8123","launched":false}}]"#)
            == [.webLaunchURL(URL(string: "http://localhost:8123")!)])
        #expect(FlutterDaemon.parse(#"[{"event":"app.debugPort","params":{"appId":"85d1","port":55888,"wsUri":"ws://127.0.0.1:55888/bBJ=/ws"}}]"#)
            == [.debugPort(wsURI: URL(string: "ws://127.0.0.1:55888/bBJ=/ws")!)])
        #expect(FlutterDaemon.parse(#"[{"event":"app.progress","params":{"appId":"85d1","id":"1","progressId":null,"message":"Waiting for connection…","finished":false}}]"#)
            == [.progress(id: "1", message: "Waiting for connection…", finished: false)])
        #expect(FlutterDaemon.parse(#"[{"event":"app.log","params":{"appId":"85d1","log":"Oops","error":true}}]"#) == [.log("Oops", isError: true)])
        #expect(FlutterDaemon.parse(#"[{"event":"app.stop","params":{"appId":"85d1"}}]"#) == [.stopped(error: nil)])
    }

    @Test func plainLinesAreTheToolsOwnText() {
        #expect(FlutterDaemon.parse("lib/main.dart is being served at http://localhost:8123") == [.text("lib/main.dart is being served at http://localhost:8123")])
        #expect(FlutterDaemon.parse("   ").isEmpty)
        // Looks like JSON but isn't.
        #expect(FlutterDaemon.parse("[{not json}]") == [.text("[{not json}]")])
    }

    @Test func readsAnswersToCommands() {
        #expect(FlutterDaemon.parse(#"[{"id":3,"result":{"code":0,"message":""}}]"#) == [.response(id: 3, code: 0, message: nil)])
        #expect(FlutterDaemon.parse(#"[{"id":4,"result":{"code":1,"message":"Failed to recompile application."}}]"#)
            == [.response(id: 4, code: 1, message: "Failed to recompile application.")])
        #expect(FlutterDaemon.parse(#"[{"id":5,"error":"app not found"}]"#) == [.response(id: 5, code: 1, message: "app not found")])
    }

    @Test func writesCommandsAsOneLine() throws {
        let data = FlutterDaemon.restart(id: 7, appID: "abc", full: true)
        #expect(data.last == 0x0A)
        let list = try #require(try JSONSerialization.jsonObject(with: data.dropLast()) as? [[String: Any]])
        #expect(list.count == 1)
        #expect(list[0]["id"] as? Int == 7)
        #expect(list[0]["method"] as? String == "app.restart")
        let params = try #require(list[0]["params"] as? [String: Any])
        #expect(params["appId"] as? String == "abc")
        #expect(params["fullRestart"] as? Bool == true)
        let stop = try #require(try JSONSerialization.jsonObject(with: FlutterDaemon.stop(id: 8, appID: "abc").dropLast()) as? [[String: Any]])
        #expect(stop[0]["method"] as? String == "app.stop")
    }

    @Test func runsOnTheWebServerDeviceOnLocalhost() {
        #expect(FlutterDaemon.runArguments(port: nil) == ["run", "--machine", "-d", "web-server", "--web-hostname", "localhost"])
        #expect(FlutterDaemon.runArguments(port: 8123).suffix(2) == ["--web-port", "8123"])
    }
}

@Suite struct FlutterPageTests {
    @Test func onlyPagesServedFromThisMac() {
        for local in ["http://localhost:8123", "http://127.0.0.1:5000/#/home", "https://localhost", "http://[::1]:8080",
                      "http://app.localhost:3000", "http://0.0.0.0:9000"] {
            #expect(FlutterAddress.isLocal(URL(string: local)!), "\(local)")
        }
        for remote in ["https://flutter.dev", "http://192.168.1.4:8080", "file:///tmp/index.html", "http://127.0.0.1.example.com",
                       "http://localhostfake.com"] {
            #expect(!FlutterAddress.isLocal(URL(string: remote)!), "\(remote)")
        }
    }

    @Test func pagesOfOneAppShareAnOrigin() {
        #expect(FlutterAddress.origin(URL(string: "http://localhost:8123/#/settings")!) == "http://localhost:8123")
        #expect(FlutterAddress.origin(URL(string: "http://LOCALHOST:8123/")!) == "http://localhost:8123")
        #expect(FlutterAddress.origin(URL(string: "http://localhost/")!) == "http://localhost:80")
        #expect(FlutterAddress.origin(URL(string: "http://[::1]:8080/")!) == "http://[::1]:8080")
        #expect(FlutterAddress.origin(URL(string: "about:blank")!) == nil)
        #expect(FlutterAddress.port(URL(string: "https://localhost/")!) == 443)
    }

    @Test func probeResults() {
        let debug = FlutterPageProbe(["debug": true, "renderer": "canvaskit", "title": "lintel_demo"] as [String: Any])
        #expect(debug == FlutterPageProbe(isDebug: true, renderer: "canvaskit", title: "lintel_demo"))
        // A release build (DevTools itself is one): Flutter, but nothing to reload.
        #expect(FlutterPageProbe(["debug": false, "renderer": "", "title": ""] as [String: Any]) == FlutterPageProbe(isDebug: false))
        #expect(FlutterPageProbe(NSNull()) == nil)
        #expect(FlutterPageProbe(nil) == nil)
    }
}

@Suite struct FlutterVMServiceAddressTests {
    @Test func findsDDSInDWDSRefusal() {
        // What DWDS 26 answers once DDS has taken over (the address really is given twice).
        let refusal = "Cannot connect directly to the VM service as a Dart Development Service (DDS) instance has taken control and can be found "
            + "at http://127.0.0.1:55888/bBJRUnMfXIw=/.http://127.0.0.1:55888/bBJRUnMfXIw=/."
        #expect(FlutterVMServiceAddress.ddsAddress(inRefusal: refusal) == URL(string: "http://127.0.0.1:55888/bBJRUnMfXIw=/"))
        #expect(FlutterVMServiceAddress.ddsAddress(inRefusal: "Forbidden") == nil)
    }

    @Test func convertsBetweenHTTPAndWebSocket() {
        let http = URL(string: "http://127.0.0.1:55888/bBJRUnMfXIw=/")!
        let ws = URL(string: "ws://127.0.0.1:55888/bBJRUnMfXIw=/ws")!
        #expect(FlutterVMServiceAddress.webSocket(http) == ws)
        #expect(FlutterVMServiceAddress.webSocket(URL(string: "http://127.0.0.1:44456/JbX=")!) == URL(string: "ws://127.0.0.1:44456/JbX=/ws"))
        #expect(FlutterVMServiceAddress.webSocket(ws) == ws)
        #expect(FlutterVMServiceAddress.http(ws) == http)
        #expect(FlutterVMServiceAddress.webSocket(URL(string: "file:///x")!) == nil)
    }

    @Test func devToolsAsDDSServesIt() {
        let ws = URL(string: "ws://127.0.0.1:55888/bBJRUnMfXIw=/ws")!
        // As `flutter run` prints it: http://127.0.0.1:55888/bBJRUnMfXIw=/devtools/?uri=ws://127.0.0.1:55888/bBJRUnMfXIw=/ws
        let url = FlutterVMServiceAddress.devTools(forWebSocket: ws)
        #expect(url?.absoluteString.hasPrefix("http://127.0.0.1:55888/bBJRUnMfXIw=/devtools/?uri=") == true)
        #expect(URLComponents(url: url!, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == ws.absoluteString)
    }

    @Test func readsDDSAndFlutterArguments() {
        let dds = ["/flutter/bin/cache/dart-sdk/bin/dartaotruntime", "/flutter/bin/cache/dart-sdk/bin/snapshots/dds_aot.dart.snapshot",
                   "--vm-service-uri=http://127.0.0.1:44456/JbXHWhWHFXk=", "--bind-address=127.0.0.1", "--bind-port=0", "--serve-devtools"]
        #expect(FlutterVMServiceAddress.ddsTarget(arguments: dds) == URL(string: "http://127.0.0.1:44456/JbXHWhWHFXk="))
        #expect(FlutterVMServiceAddress.ddsTarget(arguments: ["/usr/bin/python3", "--vm-service-uri=http://x/"]) == nil)
        let tool = ["/flutter/bin/cache/dart-sdk/bin/dartvm", "--packages=/flutter/packages/flutter_tools/.dart_tool/package_config.json",
                    "/flutter/bin/cache/flutter_tools.snapshot", "run", "-d", "web-server", "--web-port", "8123"]
        #expect(FlutterVMServiceAddress.flutterDevice(arguments: tool) == "web-server")
        #expect(FlutterVMServiceAddress.flutterDevice(arguments: tool.prefix(4) + ["--device-id=chrome"]) == "chrome")
        #expect(FlutterVMServiceAddress.flutterDevice(arguments: tool.prefix(4) + ["-dchrome"]) == "chrome")
        #expect(FlutterVMServiceAddress.flutterDevice(arguments: ["/bin/zsh"]) == nil)
    }

    @Test func readsAProcessArgumentBuffer() {
        // argc, the executable path, padding, then the arguments (and the environment after them).
        var bytes: [UInt8] = [3, 0, 0, 0]
        bytes += Array("/usr/bin/dart".utf8) + [0, 0, 0]
        for arg in ["dart", "run", "--x=1", "HOME=/Users/me"] { bytes += Array(arg.utf8) + [0] }
        #expect(ProcessArguments.parse(bytes) == ["dart", "run", "--x=1"])
        #expect(ProcessArguments.parse([1, 0]) == nil)
    }
}

@Suite struct FlutterProjectTests {
    func folder(pubspec: String?, web: Bool) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("flutter-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        if let pubspec { try pubspec.write(to: url.appendingPathComponent("pubspec.yaml"), atomically: true, encoding: .utf8) }
        if web { try FileManager.default.createDirectory(at: url.appendingPathComponent("web"), withIntermediateDirectories: true) }
        return url
    }

    let app = """
    name: lintel_demo
    description: "A new Flutter project."
    environment:
      sdk: ^3.11.1
    dependencies:
      flutter:
        sdk: flutter
    """

    @Test func aFlutterAppWithWebSupport() throws {
        let url = try folder(pubspec: app, web: true)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(FlutterProject.read(url) == .success(FlutterProject(directory: url, name: "lintel_demo")))
    }

    @Test func saysWhatIsMissing() throws {
        let noWeb = try folder(pubspec: app, web: false)
        let dart = try folder(pubspec: "name: tool\ndependencies:\n  args: ^2.0.0\n", web: true)
        let empty = try folder(pubspec: nil, web: true)
        defer { for url in [noWeb, dart, empty] { try? FileManager.default.removeItem(at: url) } }
        #expect(FlutterProject.read(noWeb) == .failure(.noWeb(name: "lintel_demo")))
        #expect(FlutterProject.read(dart) == .failure(.notFlutter))
        #expect(FlutterProject.read(empty) == .failure(.noPubspec))
    }

    @Test func pubspecDetails() {
        #expect(FlutterProject.packageName(pubspec: "# comment\nname: 'shop_app'\n") == "shop_app")
        #expect(FlutterProject.packageName(pubspec: "description: x\n") == nil)
        #expect(!FlutterProject.usesFlutter(pubspec: "dependencies:\n  # sdk: flutter\n"))
    }

    @Test func looksForFlutterWhereItUsuallyIs() {
        let home = URL(fileURLWithPath: "/Users/me")
        let project = URL(fileURLWithPath: "/Users/me/apps/shop")
        let list = FlutterSDK.candidates(project: project, remembered: "/opt/sdk/bin/flutter",
                                         environment: ["FLUTTER_ROOT": "/fl", "PATH": "/usr/bin:/Users/me/flutter/bin"], home: home)
            .map(\.path)
        #expect(list.first == "/opt/sdk/bin/flutter")
        #expect(list[1] == "/Users/me/apps/shop/.fvm/flutter_sdk/bin/flutter")
        #expect(list.contains("/fl/bin/flutter"))
        #expect(list.contains("/Users/me/development/flutter/bin/flutter"))
        #expect(list.contains("/opt/homebrew/bin/flutter"))
        // ~/flutter/bin comes from PATH and from the usual places: once.
        #expect(list.filter { $0 == "/Users/me/flutter/bin/flutter" }.count == 1)
    }

    @Test func theCommandInAChosenFolder() {
        #expect(FlutterSDK.command(inChosen: URL(fileURLWithPath: "/sdk/flutter", isDirectory: true)).path == "/sdk/flutter/bin/flutter")
        #expect(FlutterSDK.command(inChosen: URL(fileURLWithPath: "/sdk/flutter/bin", isDirectory: true)).path == "/sdk/flutter/bin/flutter")
        #expect(FlutterSDK.command(inChosen: URL(fileURLWithPath: "/sdk/flutter/bin/flutter", isDirectory: false)).path == "/sdk/flutter/bin/flutter")
    }

    @Test func theToolGetsAPathWithGit() {
        let path = FlutterSDK.path(for: URL(fileURLWithPath: "/sdk/bin/flutter"), inherited: "/usr/bin:/custom")
        #expect(path.hasPrefix("/sdk/bin:/usr/bin:/custom"))
        #expect(path.contains("/opt/homebrew/bin"))
        #expect(path.components(separatedBy: ":").filter { $0 == "/usr/bin" }.count == 1)
    }
}

@Suite struct FlutterLogTests {
    @Test func keepsTheNewestLinesAndCountsErrors() {
        var log = FlutterLog(limit: 3)
        log.append("one", level: .info)
        log.append("two", level: .error)
        log.append("  \n", level: .error)   // nothing to show
        log.append("three", level: .tool)
        log.append("four", level: .info)
        #expect(log.lines.map(\.text) == ["two", "three", "four"])
        #expect(log.errorCount == 1)
        log.append("five", level: .info)
        #expect(log.errorCount == 0)
        #expect(log.text == "[flutter] three\nfour\nfive")
        log.clear()
        #expect(log.lines.isEmpty && log.errorCount == 0)
    }

    @Test func oneCompileErrorIsOneProblem() {
        var log = FlutterLog()
        log.append("Performing hot reload...", level: .tool)
        for line in ["lib/main.dart:58:21: Error: Expected ';' after this.", "  int _counter = 0; BROKEN", "                    ^^^^^^"] {
            log.append(line, level: .error)
        }
        log.append("Reloaded application in 120ms.", level: .tool)
        log.append("Failed again", level: .error)
        #expect(log.errorCount == 2)
        #expect(FlutterToolNoise.isStartupOnly("Waiting for connection from debug service on Web Server..."))
    }

    @Test func consoleCallsBecomeLines() {
        let call: [String: Any] = ["type": "log", "args": [["type": "string", "value": "count:"], ["type": "number", "value": 3]]]
        #expect(FlutterConsole.line(method: "Runtime.consoleAPICalled", params: call)?.0 == "count: 3")
        let error: [String: Any] = ["type": "error", "args": [["type": "string", "value": "boom"]]]
        #expect(FlutterConsole.line(method: "Runtime.consoleAPICalled", params: error)?.1 == .error)
        let warning: [String: Any] = ["type": "warning", "args": [["type": "object", "description": "Object"]]]
        #expect(FlutterConsole.line(method: "Runtime.consoleAPICalled", params: warning).map { "\($0.0) \($0.1)" } == "Object warning")
        #expect(FlutterConsole.line(method: "Runtime.consoleAPICalled", params: ["type": "clear", "args": []]) == nil)
        #expect(FlutterConsole.line(method: "Page.loadEventFired", params: [:]) == nil)
    }

    @Test func stylingIsDropped() {
        let args: [[String: Any]] = [["type": "string", "value": "%cDWDS%c ready"], ["type": "string", "value": "color: blue"],
                                     ["type": "string", "value": "color: inherit"], ["type": "boolean", "value": true]]
        #expect(FlutterConsole.render(args) == "DWDS ready true")
    }

    @Test func uncaughtExceptions() {
        let thrown: [String: Any] = ["exceptionDetails": ["text": "Uncaught", "exception": ["description": "Error: bad state\n    at main"]]]
        let line = FlutterConsole.line(method: "Runtime.exceptionThrown", params: thrown)
        #expect(line?.0 == "Error: bad state\n    at main")
        #expect(line?.1 == .error)
    }

    @Test func reloadTimings() {
        #expect(FlutterText.timing(fromToolLine: "Reloaded application in 312ms.") == "Reloaded in 312 ms")
        #expect(FlutterText.timing(fromToolLine: "Restarted application in 1,204ms.") == "Restarted in 1,204 ms")
        #expect(FlutterText.timing(fromToolLine: "Reloaded 2 of 714 libraries in 1.2s.") == "Reloaded in 1.2 s")
        #expect(FlutterText.timing(fromToolLine: "Hello") == nil)
    }
}

@Suite struct FlutterErrorBlockTests {
    @Test func aFlutterErrorIsOneProblem() {
        var blocks = FlutterErrorBlocks()
        var log = FlutterLog()
        let printed = ["build v1",
                       "══╡ EXCEPTION CAUGHT BY WIDGETS LIBRARY ╞═══════════════════════════",
                       "The following assertion was thrown building MyHomePage:",
                       "dart-sdk/lib/async/zone.dart 962:54     runUnary",
                       "════════════════════════════════════════════════════════════════════",
                       "build v2",
                       "Another exception was thrown: A RenderFlex overflowed by 12 pixels on the right."]
        for line in printed {
            let (level, starts) = blocks.classify(line, level: .info)
            log.append(line, level: level, counts: starts)
        }
        #expect(log.lines.map(\.level) == [.info, .error, .error, .error, .error, .info, .error])
        #expect(log.errorCount == 2)
        #expect(!blocks.inside)
    }

    @Test func flutterLinesThatAreWrongInLintel() {
        #expect(FlutterToolNoise.isNoise("The web-server device requires the Dart Debug Chrome extension for debugging. Consider using the Chrome or Edge devices for an improved development workflow."))
        #expect(!FlutterToolNoise.isNoise("lib/main.dart is being served at http://localhost:8123"))
    }
}
