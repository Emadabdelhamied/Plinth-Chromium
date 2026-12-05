import AppKit
import Foundation

/// Scripted checks of the device frame (see DebugSteps.swift).
extension DebugSteps {
    static func runDevices(_ command: String, _ arg: String, _ app: ChromiumApp) async -> Bool {
        let devices = app.devices
        let wid = app.keyWindowID ?? app.store.windows.first?.id
        let page = wid.flatMap { app.store.window($0)?.selectedPageID }

        switch command {
        case "device":
            // device [on|off|<profile id>]: frames the front page (as that device), or stops.
            guard let page else { log("device: no page"); return true }
            switch arg {
            case "off": devices.unframe(page)
            case "", "on": devices.frame(page, as: nil)
            default:
                guard DeviceProfile.all.contains(where: { $0.id == arg }) || arg == DeviceProfile.customID else {
                    log("device: no device \(arg); one of \(DeviceProfile.all.map(\.id).joined(separator: ", "))")
                    return true
                }
                devices.frame(page, as: arg)
            }
            try? await Task.sleep(for: .milliseconds(400))
            log("device: framed=\(devices.isFramed(page)) as=\(devices.state(of: page)?.profileID ?? "-")")
        case "devicekey":
            // ⇧⌘M through the menu bar.
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
                                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                                               characters: "M", charactersIgnoringModifiers: "m", isARepeat: false, keyCode: 46) else { return true }
            let handled = NSApp.mainMenu?.performKeyEquivalent(with: event) ?? false
            try? await Task.sleep(for: .milliseconds(300))
            log("devicekey: handled=\(handled) framed=\(page.map(devices.isFramed) ?? false)")
        case "devicerotate":
            guard let page else { return true }
            devices.update(page) { $0.landscape.toggle() }
            log("devicerotate: landscape=\(devices.state(of: page)?.landscape ?? false)")
        case "devicescheme":
            // devicescheme light|dark|system
            guard let page, let scheme = DeviceFrameState.Scheme(rawValue: arg) else { log("devicescheme: light, dark or system"); return true }
            devices.update(page) { $0.scheme = scheme }
            log("devicescheme: \(scheme)")
        case "devicesize":
            // devicesize <w>x<h> [ios|android|desktop]: a custom size.
            guard let page else { return true }
            let parts = arg.split(separator: " ")
            let size = parts.first?.split(separator: "x").compactMap { Int($0) } ?? []
            guard size.count == 2 else { log("devicesize: <w>x<h> [platform]"); return true }
            devices.update(page) {
                $0.profileID = DeviceProfile.customID
                $0.customWidth = size[0]
                $0.customHeight = size[1]
                if parts.count > 1, let platform = DeviceProfile.Platform.allCases.first(where: { $0.rawValue.lowercased() == parts[1].lowercased() }) {
                    $0.customPlatform = platform
                }
            }
            log("devicesize: \(devices.state(of: page)?.profile.width ?? 0)x\(devices.state(of: page)?.profile.height ?? 0)")
        case "devicestate":
            // What is framed, where its window sits in Lintel's window, and what the page itself sees.
            guard let wid, let page else { log("devicestate: no page"); return true }
            let state = devices.state(of: page)
            let stage = devices.stage(for: page, in: wid)
            var line = "devicestate: framed=\(state != nil)"
            if let state, let stage {
                let p = state.profile
                line += " device=\(p.id) \(p.width)x\(p.height)@\(p.scaleFactor) \(p.platform.title) landscape=\(state.landscape) "
                    + "scheme=\(state.scheme.rawValue) room=\(NSStringFromRect(stage.room)) screen=\(NSStringFromRect(stage.screen)) "
                    + "scale=\(stage.scale)"
            }
            if let browser = app.pool.existing(page), let host = browser.hostWindow, let window = app.controller(for: wid)?.window {
                let local = NSRect(x: host.frame.minX - window.frame.minX, y: window.frame.maxY - host.frame.maxY,
                                   width: host.frame.width, height: host.frame.height)
                line += " pageWindow=\(NSStringFromRect(local))"
                let seen: String? = await withCheckedContinuation { done in
                    browser.evaluateJavaScript("[innerWidth, innerHeight, devicePixelRatio, navigator.platform, navigator.maxTouchPoints, "
                        + "matchMedia('(pointer: coarse)').matches, matchMedia('(prefers-color-scheme: dark)').matches, "
                        + "navigator.userAgent].join(' | ')") { done.resume(returning: $0 as? String) }
                }
                line += " page=[\(seen ?? "-")]"
            }
            log(line)
        default:
            return false
        }
        return true
    }
}
