import AppKit
import Foundation

/// Scripted checks of the Flutter bar (see DebugSteps.swift).
extension DebugSteps {
    static func runFlutter(_ command: String, _ arg: String, _ app: ChromiumApp) async -> Bool {
        let flutter = app.flutter
        let wid = app.keyWindowID ?? app.store.windows.first?.id
        /// The key window's bar session, or the last one started.
        func session() -> FlutterSession? {
            wid.flatMap { flutter.session(flutter.bars[$0]?.target?.session) } ?? flutter.sessions.last
        }
        func describe(_ s: FlutterSession) -> String {
            "\(s.kind == .lintel ? "lintel" : "outside") name=\(s.name) origin=\(s.origin ?? "-") phase=\(s.phase) "
                + "result=\(s.result ?? "-")\(s.resultIsError ? " (error)" : "") devtools=\(s.devTools != nil) "
                + "log=\(s.log.lines.count) errors=\(s.log.errorCount) device=\(s.otherDevice ?? "web-server")"
        }
        /// Waits up to `seconds` for `done`, a tenth of a second at a time.
        func wait(_ seconds: Double, until done: () -> Bool) async {
            let end = Date().addingTimeInterval(seconds)
            while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(100)) }
        }

        switch command {
        case "flutterrun":
            // flutterrun <folder>: runs the project from Lintel in the key window, as Run Flutter App… does.
            let folder = URL(fileURLWithPath: (arg as NSString).expandingTildeInPath, isDirectory: true)
            let s = flutter.run(projectAt: folder, in: wid, askForSDK: false)
            log("flutterrun: \(s.map(describe) ?? "not started") command=\(s?.run?.command.path ?? "-")")
        case "flutterwait":
            // flutterwait [s]: waits until the bar's session is running, stopped or unreachable (60 s by default).
            await wait(Double(arg) ?? 60) {
                guard let s = session() else { return false }
                switch s.phase {
                case .running, .stopped, .unreachable: return true
                default: return false
                }
            }
            log("flutterwait: \(session().map(describe) ?? "no session")")
        case "flutterstate":
            for s in flutter.sessions { log("fluttersession: \(describe(s))") }
            for (page, state) in flutter.pages {
                log("flutterpage: \(app.store.page(page)?.url.absoluteString ?? "-") origin=\(state.origin) debug=\(state.probe.isDebug) "
                    + "renderer=\(state.probe.renderer ?? "-")")
            }
            if let wid {
                let state = flutter.bars[wid] ?? FlutterBarState()
                let bar = flutter.barWindow(for: wid)
                let window = app.controller(for: wid)?.window
                let local = bar.flatMap { b in window.map { w in
                    NSRect(x: b.frame.minX - w.frame.minX, y: w.frame.maxY - b.frame.maxY, width: b.frame.width, height: b.frame.height)
                } }
                log("flutterbar: target=\(state.target.flatMap { flutter.session($0.session)?.name } ?? "-") "
                    + "onPage=\(state.target?.page.flatMap { app.store.page($0)?.url.absoluteString } ?? "-") "
                    + "shown=\(bar?.parent != nil && bar?.isVisible == true) frame=\(local.map { NSStringFromRect($0) } ?? "-") "
                    + "logs=\(state.logsOpen) shrunk=\(state.minimised) appearance=\(NSApp.effectiveAppearance.name.rawValue)")
            }
        case "flutterreload", "flutterrestart":
            // Hot reload or restart on the bar's session; waits for the answer (two minutes at most).
            guard let s = session() else { log("\(command): no session"); return true }
            s.reload(full: command == "flutterrestart")
            await wait(120) { !s.isBusy }
            log("\(command): \(describe(s))")
        case "flutterkey":
            // flutterkey reload|restart: ⌥⌘R or ⇧⌥⌘R through the menu bar, the way a key press in the page reaches it.
            let restart = arg == "restart"
            let flags: NSEvent.ModifierFlags = restart ? [.command, .option, .shift] : [.command, .option]
            let characters = restart ? "R" : "r"
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: 0, context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                               isARepeat: false, keyCode: 15) else { return true }
            let handled = NSApp.mainMenu?.performKeyEquivalent(with: event) ?? false
            try? await Task.sleep(for: .milliseconds(200))
            if let s = session() { await wait(120) { !s.isBusy } }
            log("flutterkey \(arg): handled=\(handled) \(session().map(describe) ?? "no session")")
        case "flutterlog":
            // flutterlog [n]: the last n lines of the bar's log (20 by default).
            guard let s = session() else { log("flutterlog: no session"); return true }
            for line in s.log.lines.suffix(Int(arg) ?? 20) {
                log("flutterlog [\(line.level.rawValue)] \(line.text.replacingOccurrences(of: "\n", with: " ⏎ ").prefix(300))")
            }
        case "flutterlogs":
            if let wid { flutter.toggleLogs(in: wid) }
        case "fluttershrink":
            if let wid { flutter.bars[wid, default: FlutterBarState()].minimised.toggle() }
        case "flutterdevtools":
            guard let s = session(), let wid else { log("flutterdevtools: no session"); return true }
            flutter.openDevTools(for: s, in: wid)
            try? await Task.sleep(for: .milliseconds(500))
            let split = app.store.window(wid)?.split
            log("flutterdevtools: url=\(s.devTools?.absoluteString ?? "-") split=\(split.map { "\(app.store.page($0.leading)?.url.host ?? "-")|\(app.store.page($0.trailing)?.url.path ?? "-")" } ?? "none") "
                + "pages=\((app.store.window(wid)?.sites ?? []).flatMap(\.pages).map(\.name))")
        case "flutterstop":
            guard let s = session() else { log("flutterstop: no session"); return true }
            s.stop()
            await wait(20) { s.isStopped }
            log("flutterstop: \(describe(s)) process=\(s.isRunningProcess)")
        case "flutterprobe":
            // What the bar learns from the selected page.
            guard let wid, let page = app.store.window(wid)?.selectedPageID, let browser = app.pool.existing(page) else {
                log("flutterprobe: no page"); return true
            }
            let value: Any? = await withCheckedContinuation { done in
                browser.evaluateJavaScript(FlutterPageProbe.script) { done.resume(returning: $0) }
            }
            log("flutterprobe: \(FlutterPageProbe(value).map { "debug=\($0.isDebug) renderer=\($0.renderer ?? "-") title=\($0.title ?? "-")" } ?? "not Flutter")")
        case "flutterfind":
            // flutterfind <port>: the flutter run serving that port, as the bar finds it.
            let found = await Task.detached { await FlutterDiscovery.find(port: Int(arg) ?? 0) }.value
            log("flutterfind: \(found)")
        case "flutterbarshot":
            // flutterbarshot <file.png>: the bar as drawn (its own window only, no screen recording needed).
            guard let wid, let bar = flutter.barWindow(for: wid), let view = bar.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { log("flutterbarshot: no bar"); return true }
            view.cacheDisplay(in: view.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) { try? png.write(to: URL(fileURLWithPath: arg)) }
            log("flutterbarshot: \(Int(view.bounds.width))x\(Int(view.bounds.height)) \(arg)")
        default:
            return false
        }
        return true
    }
}
