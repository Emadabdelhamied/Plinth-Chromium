import AppKit
import SwiftUI
import PlinthCEF
import PlinthModel
import PlinthFade
import PlinthSidebar

/// Scripted checks without clicking, like the Mac app's PLINTH_STEPS hook. Steps are separated by
/// ";" and log "[steps] …" lines to stdout:
///
///   PLINTH_STEPS="wait 3; open https://example.com; layout sidebar; state; select 1; pin; quit"
///
/// wait <s> · open <url> · nav <url> · select <n> (⌘-number) · pin · unpin · closepin [n] · folder · keep · putaway ·
/// split · layout dock|sidebar · collapse · command · shelf · close · state ·
/// js <script> · readtext · dwell <s> · meaning <query> · restore · card · clickcard · mini <url> · promote · promotekey ·
/// minikey · eval <expr> · zoom [in|out|reset] · setting <name> on|off · private <url> · quit
///
/// Card autofill: cardtouchbar (the Touch Bar lookup Chromium's card popup makes for the page's window) ·
/// click <css> (a real click; on a form field it brings up Chromium's autofill suggestions)
///
/// Ask and the model server: ask [question] · askstate · askwait <s> · localmodel [s] ·
/// modelset server <url>|model <name>|outside on|off|summaries on|off|key <key>
///
/// The app icon: exporticon <folder> (an .iconset and each colourway, for Scripts/dev/make-icon.sh) · fonts
///
/// Address, quitting and updates: addresstop on|off · quitprefs [warn on|off] · quitkey <ms> (⌘Q held that long) ·
/// newpage (⌘T; setting newpage search|homepage|blank · setting homepage <address>) · xbutton (the close button) ·
/// updatecheck [version] · sleeppages [minutes]
///
/// Closing and Home (Home.swift): selectpin [n] (a click on the n-th pin) · closetab (⌘W) · home (what the window
/// shows, and which pins are open) · homeclick (Home's search bar) · homestate (Home's tiles and shelf rows) ·
/// startup fresh|last
///
/// The address above the page and the page's canvas: copylink (the link before the address) · pasteboard ·
/// chromeclick <x> <y> (a real click on Lintel's own window, in points from its top-left) · canvas (the colour the page's
/// view shows where the page paints nothing) · pageshot [file] (Chromium's picture of the page, and its corner's colour) ·
/// devtools <method> [json] (one DevTools method on the page) · inspect [state|close|width <points>|key w|i|mod] (Developer
/// Tools docked beside the page: View → Developer Tools, which toggles them; where they are; the header's close button;
/// a drag of their left edge; ⌘W, ⌥⌘I or ⌘ by itself typed into them). PLINTH_PASTEBOARD=<name> keeps copying off the real pasteboard.
///
/// Extensions (DebugExtensionSteps.swift): extensions · extpin · extclick · extstate · popupstate and more.
///
/// Site Settings and Clear browsing data (DebugSiteSteps.swift): siteset <permission> default|<site> allow|block|ask|remove ·
/// sitestate [permission] · cleardata [history] [cookies] [cache] [lastHour|lastDay|lastWeek|allTime]
///
/// Bookmarks, history, import, passwords and sync (DebugFeatureSteps.swift): bookmark · bookmarks · history ·
/// bmstate · historycount · clearhistory · import <browser> · arcimport [pins tabs history bookmarks search signins passwords] · arcstate · cookieseed <host> <name> <value> · pw add|list|answer|pending|delete|clear … ·
/// pwimport <browser> · pwcsv <file> · pwfocus <css> · pwtype <css> <text> · pwsubmit <css> · pwvalue <css> ·
/// sync · syncon · syncoff · syncpeer · syncnow · shot <png> · settingsat <section> · settingssize <w> <h> ·
/// otherapp open|cancel|ask (how a link for another app, such as System Settings, is answered; OtherApps.swift)
///
/// The welcome guide and peek (DebugWelcomePeekSteps.swift): welcome [card] · welcomestate · welcomenext ·
/// welcomeback · welcomego <card> · welcomeskip · welcomeimport · welcomekey <key> · peek <url> · peekstate · peekopen ·
/// peekclose · peekfocuspage · key <key> · peekclickout · shiftclick <css>
///
/// Popups (DebugPopupSteps.swift): popup state|close|expand|split|back|reload|clickout|button <0-2>|escape|cmdw|
/// eval <js>|click <css> (window.open cards; `click <css>` on the page is the real click that opens one) ·
/// fullscreen on|off (the macOS full screen of the key window)
///
/// The level-up card (LevelUp/DebugLevelUpSteps.swift): levelup [n] [from m] [still] · levelup state|dismiss|live|…
/// Group suggestions (DebugGroupSteps.swift): groupuse <rounds> · groupoffer · groupstate · groupnotnow ·
/// groupnever · groupson
/// The command bar (DebugSearchSteps.swift): location · type <text> · up · down · return [cmd|option] ·
/// head <query> · newwindow · window <n> · minimise <n> · closewindow <n> · tabs · appearance light|dark
/// Spaces (Spaces/DebugSpaceSteps.swift): spaces · space new|switch|next|prev|move|profile|editor|save|delete|
/// colour <…> · sharepin · link <url> [bundle id]
/// Recently Closed, switching, sound, picture in picture and the blocker (DebugBatchSteps.swift): reopen (⇧⌘T) ·
/// closed (the Recently Closed menu) · reopenitem <n> · switcher [back] (⌃Tab, ⌃⇧Tab) · switcherlet (Control let go) ·
/// switcherstate · sound (what plays and what is muted) · mutepage · mutesite · pipstate
/// The Flutter bar (Flutter/DebugFlutterSteps.swift): flutterrun <folder> · flutterwait [s] · flutterstate ·
/// flutterreload · flutterrestart · flutterkey reload|restart (⌥⌘R, ⇧⌥⌘R) · flutterlog [n] · flutterlogs (open or close the log) · fluttershrink ·
/// flutterdevtools · flutterstop · flutterprobe · flutterfind <port> · flutterbarshot <png>
/// The device frame (Devices/DebugDeviceSteps.swift): device [on|off|<device id>] · devicekey (⇧⌘M) · devicerotate ·
/// devicescheme light|dark|system · devicesize <w>x<h> [ios|android|desktop] · devicestate (frames, and what the page sees)
/// The Toolbox (Toolbox/DebugToolboxSteps.swift): toolbox [jsonToDart|markdown|request|close] · dart <json|@file> ·
/// dartoption <name>=<value> · dartcode [n] · md <path>|page|paste|link <url> · mdoption <name>=<value> · mdtext [n] ·
/// request [METHOD] <url> · requestcurl <command> · requestheader <Name: value> · requestbody json|text|xml <text|@file> ·
/// requestvar <name>=<value> [secret] · requestcode curl|http|dio · requestnew · requesthistory [n] · toolboxsave [secret to look for]
@MainActor
enum DebugSteps {
    static func runIfRequested(_ app: ChromiumApp) {
        guard let script = ProcessInfo.processInfo.environment["PLINTH_STEPS"] else { return }
        let steps = script.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        Task { @MainActor in
            for step in steps {
                let parts = step.split(separator: " ", maxSplits: 1).map(String.init)
                let arg = parts.count > 1 ? parts[1] : ""
                await run(parts[0], arg, app)
            }
        }
    }

    /// The SwiftUI marks (sidebar and About, and the welcome guide's, finished and half built), as PNGs.
    private static func renderMarks(to folder: URL) throws {
        func save(_ view: some View, _ name: String, dark: Bool) throws {
            let renderer = ImageRenderer(content: view.environment(\.colorScheme, dark ? .dark : .light))
            renderer.scale = 2
            guard let tiff = renderer.nsImage?.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) else { return }
            try png.write(to: folder.appending(path: name))
        }
        try save(LintelMarkView(size: 120, tile: true).padding(10).background(Color.white), "mark-tile.png", dark: false)
        try save(LintelMarkView(size: 120).padding(10).background(Color.white), "mark-light.png", dark: false)
        try save(LintelMarkView(size: 120).padding(10).background(Color(white: 0.12)), "mark-dark.png", dark: true)
        try save(WelcomeMark(dark: false, size: 120).padding(10).background(Color.white), "welcome-light.png", dark: false)
        try save(WelcomeMark(dark: true, size: 120).padding(10).background(Color(white: 0.12)), "welcome-dark.png", dark: true)
        try save(WelcomeMark(dark: false, size: 120, posts: 1, beam: 0.5, sky: 0, sun: 0).padding(10).background(Color.white),
                 "welcome-building.png", dark: false)
    }

    static func log(_ text: String) {
        print("[steps] \(text)")
        fflush(stdout)
    }

    private static func run(_ command: String, _ arg: String, _ app: ChromiumApp) async {
        let store = app.store!
        guard let wid = app.keyWindowID ?? store.windows.first?.id else { log("no window"); return }
        let window = { store.window(wid) }
        let selectedSite = { window()?.selectedPageID.flatMap { window()?.site(containing: $0) } }
        switch command {
        case "wait":
            try? await Task.sleep(for: .seconds(Double(arg) ?? 1))
        case "open":
            if let url = URL(string: arg) { store.openPage(url: url, in: wid) }
        case "nav":
            if let url = URL(string: arg), let page = window()?.selectedPageID { store.navigate(page, to: url) }
        case "select":
            store.selectByShortcut(Int(arg) ?? 1, in: wid)
        case "pin":
            if let site = selectedSite() { store.pin(site: site.id) }
        case "unpin":
            if let pin = store.pins.first { store.unpin(pin.id, into: wid) }
        case "closepin":
            // closepin [n]: the n-th pin's "Close Tab" (the first by default), then what is shown and loaded.
            let pins = store.pins
            guard let pin = pins.indices.contains((Int(arg) ?? 1) - 1) ? pins[(Int(arg) ?? 1) - 1] : nil else {
                log("closepin: no such pin"); return
            }
            app.closePinTab(pin.id)
            try? await Task.sleep(for: .milliseconds(300))
            log("closepin: \(pin.name) loaded=\(app.pool.existing(pin.page.id) != nil) "
                + "reopensAt=\(app.pool.reopenAt[pin.page.id]?.absoluteString ?? "-") "
                + "shown=\(app.shownSelection(in: wid).flatMap { store.page($0)?.name } ?? "-") home=\(app.isOnHome(wid))")
        case "selectpin":
            // selectpin [n]: the n-th pin, as a click on it in the sidebar or the bar.
            let pins = store.pins
            guard let pin = pins.indices.contains((Int(arg) ?? 1) - 1) ? pins[(Int(arg) ?? 1) - 1] : nil else {
                log("selectpin: no such pin"); return
            }
            app.handle(.selectPin(pin.id), in: wid)
        case "closetab":
            app.menuClosePage(nil)
        case "home":
            // What the window shows (nothing on Home), what Home hides, and which pins are open.
            try? await Task.sleep(for: .milliseconds(300))
            let c = app.controller(for: wid)
            log("home: onHome=\(c?.shown.isEmpty == true) hides=\(app.homeHides[wid].flatMap { store.page($0)?.name } ?? "-") "
                + "selected=\(window()?.selectedPageID.flatMap { store.page($0)?.name } ?? "-") "
                + "shown=\((c?.shown ?? []).compactMap { store.page($0)?.name }) "
                + "openPins=\(store.pins.filter { app.pool.isOpen($0.page.id) }.map(\.name)) "
                + "sites=\((window()?.sites ?? []).map(\.name)) shelf=\(store.shelf.count) title=\(c?.window.title ?? "-") "
                + "panel=\(c.map { "\($0.chrome.panel)" } ?? "-")")
        case "homeclick":
            app.controller(for: wid)?.openHomeSearch()
        case "homestate":
            // What Home lists, as HomeView works it out for this window's size.
            guard let c = app.controller(for: wid), let size = c.window.contentView?.bounds.size else { return }
            let page = c.geometry.pageFrame(in: size)
            let column = min(640, max(260, page.width - 96))
            let tiles = page.height < HomeView.roomForTiles ? [] : store.suggestedPages(limit: HomeView.tileCount(column), in: wid)
            let shelf = page.height < HomeView.roomForShelf ? [] : HomeView.recentlyPutAway(store.shelf(in: wid))
            log("homestate: onHome=\(c.shown.isEmpty) sheet=\(Int(page.width))x\(Int(page.height)) "
                + "frequent=\(tiles.map(\.title)) putAway=\(shelf.map(\.1.name))")
        case "copylink":
            // What the link before the address above the page does; logs what is on the pasteboard after.
            let copied = app.copyAddress(in: wid)
            log("copylink: copied=\(copied) pasteboard=\(ChromiumApp.addressPasteboard.string(forType: .string) ?? "-")")
        case "pasteboard":
            log("pasteboard: \(ChromiumApp.addressPasteboard.string(forType: .string) ?? "-")")
        case "chromeclick":
            // chromeclick <x> <y>: a real click on Lintel's own window (not the page), in points from its top-left.
            let xy = arg.split(separator: " ").compactMap { Double($0) }
            guard xy.count == 2, let window = app.controller(for: wid)?.window, let height = window.contentView?.bounds.height else {
                log("chromeclick: needs x and y"); return
            }
            window.makeKey()
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: xy[0], y: height - xy[1]), modifierFlags: [],
                                                  timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                  context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    NSApp.postEvent(event, atStart: false)
                }
                try? await Task.sleep(for: .milliseconds(60))
            }
            try? await Task.sleep(for: .milliseconds(300))
            log("chromeclick \(arg): panel=\(app.controller(for: wid).map { "\($0.chrome.panel)" } ?? "-")")
        case "devtools":
            // devtools <method> [json params]: one DevTools method on the selected page; logs its answer.
            let parts = arg.split(separator: " ", maxSplits: 1).map(String.init)
            guard let method = parts.first, let page = window()?.selectedPageID, let browser = app.pool.existing(page) else {
                log("devtools: no page"); return
            }
            let params = parts.count > 1 ? (try? JSONSerialization.jsonObject(with: Data(parts[1].utf8))) as? [String: Any] : nil
            let answer: String = await withCheckedContinuation { done in
                browser.callDevToolsMethod(method, params: params, timeout: 10) { result, error in
                    done.resume(returning: error ?? result.map { "\($0)" } ?? "-")
                }
            }
            log("devtools \(method): \(answer.replacingOccurrences(of: "\n", with: " "))")
        case "inspect":
            await runInspect(arg, app, wid)
        case "canvas":
            // The colour the selected page's view shows where the page paints nothing (#ffffff, or #121212 for a
            // page in its dark colour scheme), with the appearance.
            guard let page = window()?.selectedPageID, let colour = app.pool.existing(page)?.canvasColor?.usingColorSpace(.sRGB) else {
                log("canvas: no page"); return
            }
            log("canvas: " + String(format: "#%02x%02x%02x", Int((colour.redComponent * 255).rounded()), Int((colour.greenComponent * 255).rounded()),
                                    Int((colour.blueComponent * 255).rounded()))
                + " appearance=\(NSApp.effectiveAppearance.name.rawValue) page=\(store.page(page)?.name ?? "-")")
        case "pageshot":
            // pageshot [file]: Chromium's own picture of the selected page (a JPEG, whatever is on screen), and the
            // colour at its bottom-left corner, where a page with nothing there shows its canvas.
            guard let page = window()?.selectedPageID, let browser = app.pool.existing(page) else { log("pageshot: no page"); return }
            let jpeg: Data? = await withCheckedContinuation { done in browser.captureSnapshot { done.resume(returning: $0) } }
            guard let jpeg, let picture = NSBitmapImageRep(data: jpeg) else { log("pageshot: no picture"); return }
            if !arg.isEmpty { try? jpeg.write(to: URL(fileURLWithPath: arg)) }
            let corner = picture.colorAt(x: 4, y: picture.pixelsHigh - 4)?.usingColorSpace(.sRGB)
            let hex = corner.map { c in String(format: "#%02x%02x%02x", Int(c.redComponent * 255), Int(c.greenComponent * 255),
                                                Int(c.blueComponent * 255)) } ?? "-"
            log("pageshot: \(picture.pixelsWide)x\(picture.pixelsHigh) corner=\(hex) appearance=\(NSApp.effectiveAppearance.name.rawValue)")
        case "startup":
            app.settings.update { $0.startup = arg == "fresh" ? .startFresh : .restoreLastSession }
        case "addresstop":
            // addresstop on|off: the address above the page or in the sidebar; logs the strip and the page.
            app.prefs.update { $0.addressOnTop = arg == "on" }
            try? await Task.sleep(for: .milliseconds(300))
            guard let c = app.controller(for: wid), let size = c.window.contentView?.bounds.size else { return }
            log("addresstop: strip=\(c.geometry.addressStripFrame(in: size).map { NSStringFromRect($0) } ?? "-") "
                + "page=\(NSStringFromRect(c.geometry.pageFrame(in: size))) attached=\(c.chrome.attached.values.map { NSStringFromRect($0) })")
        case "newpage":
            // newpage: ⌘T through the menu; then what the window shows.
            app.menuNewPage(nil)
            try? await Task.sleep(for: .seconds(1))
            log("newpage: selected=\(window()?.selectedPageID.flatMap { store.page($0)?.url.absoluteString } ?? "-") "
                + "panel=\(app.keyController.map { "\($0.chrome.panel)" } ?? "-")")
        case "quitkey":
            // quitkey <ms>: ⌘Q posted as a key press and let go after <ms>. Held past a second, it quits.
            let number = app.keyController?.window.windowNumber ?? 0
            let post = { (type: NSEvent.EventType, flags: NSEvent.ModifierFlags) in
                if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: number, context: nil,
                                                characters: "q", charactersIgnoringModifiers: "q", isARepeat: false, keyCode: 12) {
                    NSApp.postEvent(event, atStart: false)
                }
            }
            app.quitConfirmation.commandDown = { true }
            post(.keyDown, .command)
            try? await Task.sleep(for: .milliseconds(150))
            log("quitkey \(arg): hint=\(app.quitConfirmation.isShowingHint) terminating=\(app.isTerminating)")
            try? await Task.sleep(for: .milliseconds(max(0, (Int(arg) ?? 100) - 150)))
            post(.keyUp, .command)
            try? await Task.sleep(for: .milliseconds(1500))
            log("quitkey \(arg): after release terminating=\(app.isTerminating)")
        case "quitprefs":
            // quitprefs [warn on|off]: the quitting settings.
            if arg.hasPrefix("warn ") { app.prefs.update { $0.warnBeforeQuitting = arg.hasSuffix(" on") } }
            log("quitprefs: lastWindowQuits=\(app.prefs.value.quitWhenLastWindowCloses) closingThisQuits=\(app.closingQuits(wid)) "
                + "warn=\(app.prefs.value.warnBeforeQuitting)")
        case "sleeppages":
            // sleeppages [minutes]: puts to sleep the pages unused that long (0 by default: every page out of sight).
            let before = app.pool.loadedPageIDs.count
            let slept = await app.sleepUnusedPages(after: max(0.001, (Double(arg) ?? 0) * 60))
            log("sleeppages: loaded \(before) → \(app.pool.loadedPageIDs.count), slept: \(slept.compactMap { store.page($0)?.name })")
        case "xbutton":
            // Clicks the window's close button, as a person would.
            app.controller(for: wid)?.window.standardWindowButton(.closeButton)?.performClick(nil)
        case "updatecheck":
            // updatecheck [version]: asks GitHub for the latest release, as Check for Updates does without Sparkle.
            let outcome = await GitHubUpdates.check(currentVersion: arg.isEmpty ? GitHubUpdates.currentVersion : arg)
            log("updatecheck: \(outcome)")
        case "folder":
            // Puts the first two pins into a new folder.
            if store.pins.count >= 2 { app.handle(.groupPins(store.pins[1].id, onto: store.pins[0].id), in: wid) }
        case "keep":
            if let site = selectedSite() { store.setKept(site.id, true) }
        case "putaway":
            if let site = selectedSite() { store.shelve(site: site.id) }
        case "split":
            app.menuSplitWithNext(nil)
        case "layout":
            if let layout = TabLayout(rawValue: arg) { app.prefs.update { $0.tabLayout = layout } }
        case "collapse":
            app.prefs.update { $0.sidebarCollapsed.toggle() }
        case "command":
            app.keyController?.openCommandBar(newPage: true)
        case "shelf":
            app.keyController?.toggleShelf()
        case "divider":
            // divider <x>: drags the split divider to x points from the window's left edge.
            if let x = Double(arg), let c = app.keyController { c.dragSplitDivider(to: x); c.endSplitDividerDrag() }
        case "dismiss":
            app.keyController?.dismissPanel()
        case "size":
            // size <width> <height>: the key window's size in points, centred on its screen.
            let wh = arg.split(separator: " ").compactMap { Double($0) }
            if wh.count == 2, let w = app.keyController?.window {
                w.setContentSize(NSSize(width: wh[0], height: wh[1]))
                w.center()
            }
        case "clearshelf":
            app.clearShelf(in: wid)
        case "undoshelf":
            app.undoClearShelf()
        case "ask":
            app.keyController?.openAsk()
            if !arg.isEmpty { app.keyController?.ask(arg) }
        case "askwait":
            // Waits (at most <s> seconds) for the answer to finish streaming, then logs it as askstate does.
            let deadline = Date().addingTimeInterval(Double(arg) ?? 60)
            while app.keyController?.chrome.askStreaming == true, Date() < deadline {
                try? await Task.sleep(for: .milliseconds(200))
            }
            await run("askstate", "", app)
        case "askstate":
            let chrome = app.keyController?.chrome
            log("askstate: streaming=\(chrome?.askStreaming ?? false) message=\(chrome?.askMessage ?? "-") "
                + "answer=\(chrome?.askAnswer.replacingOccurrences(of: "\n", with: " ") ?? "-")")
        case "localmodel":
            // Looks again (after waiting <s> seconds, if given) and logs the local model's status.
            app.localModel?.recheck()
            try? await Task.sleep(for: .seconds(Double(arg) ?? 1))
            log("localmodel: \(app.localModel.map { "\($0.status)" } ?? "none") ai=\(app.ai.availability) "
                + "outside=\(app.modelServerOutside ?? "-") summaries=\(app.summariesMayUseModel)")
        case "fonts":
            // Whether Space Grotesk loaded, and from which resource bundle.
            log("fonts: spaceGrotesk=\(Brand.isDisplayFontLoaded) bundle=\(Brand.resources?.bundleURL.path ?? "none")")
        case "exporticon":
            // exporticon <folder>: Lintel.iconset and a picture of each colourway (Scripts/dev/make-icon.sh),
            // and the in-app marks rendered offscreen (no screen recording needed to look at them).
            do {
                let folder = URL(fileURLWithPath: arg, isDirectory: true)
                try AppIconRenderer.exportIconSet(to: folder)
                try renderMarks(to: folder)
                log("exporticon: \(arg)")
            } catch { log("exporticon: failed: \(error.localizedDescription)") }
        case "modelset":
            // modelset server <url> | model <name> | outside on|off | summaries on|off | key <key>. The key is never logged.
            guard let local = app.localModel else { log("modelset: no model server"); return }
            let parts = arg.split(separator: " ", maxSplits: 1).map(String.init)
            let what = parts.first ?? "", value = parts.count > 1 ? parts[1] : ""
            switch what {
            case "server": local.update { $0.server = value }
            case "model": local.update { $0.model = value }
            case "outside": local.update { $0.allowsOutside = value == "on" }
            case "summaries": local.update { $0.summariesOutside = value == "on" }
            case "key": local.setAPIKey(value)
            default: log("modelset: unknown setting \(what)"); return
            }
            log("modelset: \(what) \(what == "key" ? (value.isEmpty ? "removed" : "set") : value)")
        case "close":
            app.keyController?.dismissPanel()
        case "js":
            if let page = window()?.selectedPageID { app.pool.existing(page)?.executeJavaScript(arg) }
        case "state":
            let w = window()
            let sites = (w?.sites ?? []).map { site in "\(site.name)(\(site.pages.map(\.name).joined(separator: ",")))\(site.isKept ? "*" : "")" }
            let pins = store.pins.map { $0.name + ($0.folder.map { "@" + $0.name } ?? "") }
            let selected = w?.selectedPageID.flatMap { store.page($0) }
            let browser = w?.selectedPageID.flatMap { app.pool.existing($0) }
            log("layout=\(app.prefs.value.tabLayout.rawValue) pins=\(pins) sites=\(sites) shelf=\(store.shelf.count) "
                + "selected=\(selected?.name ?? "-") url=\(selected?.url.absoluteString ?? "-") "
                + "title=\(browser?.title ?? "-") hostAttached=\(browser?.hostWindow?.parent != nil) "
                + "window=\(app.keyController.map { NSStringFromRect($0.window.frame) } ?? "-") "
                + "ai=\(app.ai.availability) minis=\(app.miniWindows.map { $0.browser?.address ?? "-" })")
        case "geom":
            if let c = app.keyController {
                log("parent \(NSStringFromRect(c.window.frame)) content \(NSStringFromRect(c.window.contentView?.frame ?? .zero)) attached \(c.chrome.attached.values.map { NSStringFromRect(c.window.convertToScreen($0)) })")
            }
            if let c = app.keyController {
                log("overlay \(NSStringFromRect(c.overlay.frame)) content \(NSStringFromRect(c.overlay.contentView?.frame ?? .zero)) ignores=\(c.overlay.ignoresMouseEvents) children=\(c.window.childWindows?.map { String(describing: type(of: $0)) } ?? [])")
            }
            for w in NSApp.windows where w.isVisible {
                log("window \(type(of: w)) \(NSStringFromRect(w.frame)) parent=\(w.parent != nil) level=\(w.level.rawValue) style=\(w.styleMask.rawValue) shadow=\(w.hasShadow) opaque=\(w.isOpaque) content=\(NSStringFromRect(w.contentView?.frame ?? .zero))")
            }
        case "flyout":
            app.keyController?.openFlyout()
        case "unflyout":
            app.keyController?.closeFlyout(after: 0)
        case "listfolder":
            if let folder = store.pins.compactMap(\.folder).first { app.prefs.update { $0.listFolders.insert(folder.id) } }
        case "downloads":
            app.keyController?.toggleDownloads()
            log("downloads: " + app.downloads.list.items.map { "\($0.filename) \($0.state)" }.joined(separator: ", "))
        case "fadenow":
            // Makes every page old enough to fade, then runs fading: checks auto-shelving end to end.
            store.setFader(FadeEngine(policy: FadePolicy(siteBaseLifetime: 2, siteLifetimePerExtraDay: 1, siteMaxLifetime: 4, pageBaseLifetime: 2, pageMaxLifetime: 4, minFadingDuration: 0.5)))
            app.scheduleFade()
            log("after fade: shelf=\(store.shelf.map { "\($0.name)(\($0.pages.count))" }) sites=\(store.window(wid)?.sites.map(\.name) ?? []) fading=\(store.window(wid)?.sites.filter { $0.fade == .fading }.map(\.name) ?? [])")
        case "group":
            // A group of the window's first two sites, as if its suggestion was accepted.
            if let sites = window()?.sites, sites.count >= 2 {
                let id = store.acceptSuggestion(GroupSuggestion(window: wid, keys: [sites[0].key, sites[1].key],
                                                                siteNames: [sites[0].name, sites[1].name]))
                log("group \(store.group(id)?.name ?? "-")")
            }
        case "windows":
            for w in NSApp.windows where w.isVisible {
                log("window \(type(of: w)) id=\(w.identifier?.rawValue ?? "-") \(NSStringFromRect(w.frame)) child=\(w.parent != nil)")
            }
        case "about":
            app.menuAbout(nil)
        case "settings":
            app.showSettings()
        case "videos":
            log("videos: \(app.nativeVideo.debugState)")
        case "eval":
            // eval <expression>: logs the result (strings, numbers, JSON-able values) from the selected page.
            guard let page = window()?.selectedPageID, let b = app.pool.existing(page) else { log("eval: no page"); return }
            let value: Any? = await withCheckedContinuation { done in b.evaluateJavaScript(arg) { done.resume(returning: $0) } }
            log("eval: \(value.map { String(describing: $0) } ?? "nil")")
        case "cardtouchbar":
            // The call Chromium's card autofill popup makes for the selected page's window (PlinthCEF guards it).
            guard let page = window()?.selectedPageID, let host = app.pool.existing(page)?.hostWindow else {
                log("cardtouchbar: no page"); return
            }
            guard let controllerClass: AnyObject = NSClassFromString("WebTextfieldTouchBarController") else {
                log("cardtouchbar: no WebTextfieldTouchBarController"); return
            }
            let controller = controllerClass.perform(NSSelectorFromString("controllerForWindow:"), with: host)?.takeUnretainedValue()
            log("cardtouchbar: window=\(NSStringFromClass(type(of: host))) controller=\(controller.map { NSStringFromClass(type(of: $0)) } ?? "nil")")
        case "click":
            // click <css>: a real click in the selected page (on a form field it brings up Chromium's autofill).
            if let (_, point) = await clickElement(arg, modifiers: [], step: "click", app) {
                log("click \(arg) at \(NSStringFromPoint(point))")
            }
        case "readtext":
            // The selected page's readable text, as semantic history and the resume card get it (lengths only).
            guard let page = window()?.selectedPageID else { log("readtext: no page"); return }
            if let text = await app.pool.readableText(for: page) {
                log("readtext: title=\(text.title) chars=\(text.text.count) focus=\(text.focusExcerpt?.count ?? -1) "
                    + "scroll=\(text.scrollFraction.map { String(format: "%.2f", $0) } ?? "-") start=\(text.text.prefix(80).replacingOccurrences(of: "\n", with: " / "))")
            } else {
                log("readtext: nil")
            }
        case "dwell":
            // Pretend the visible pages have been read for a while, then index them.
            for page in window()?.visiblePageIDs ?? [] {
                store.recordDwell(page, seconds: Double(arg) ?? 40)
                app.indexForMeaningIfNeeded(page)
            }
            log("dwell: ai=\(app.ai.availability) meaning=\(app.ai.canSearchByMeaning) indexed=\(app.indexedHistory.count)")
        case "meaning":
            let raw = await app.ai.semanticSearch(arg, limit: 8)
            log("raw '\(arg)': " + raw.map { "\($0.title)=\(String(format: "%.2f", $0.score))" }.joined(separator: ", "))
            let results = await app.semanticResults(for: arg)
            log("meaning '\(arg)': " + results.map { "\($0.title) [\($0.byMeaning)]" }.joined(separator: " | "))
        case "restore":
            // Brings the newest shelf entry back, as the shelf's Restore does.
            guard let entry = store.shelf.first, let controller = app.controller(for: wid) else { log("restore: shelf empty"); return }
            let ids = store.restore(entry: entry.id, page: nil, into: wid)
            controller.refreshContent()
            controller.showResumeCard(forRestored: ids)
            log("restore: \(entry.name) pages=\(ids.count)")
        case "card":
            guard let controller = app.controller(for: wid) else { return }
            let card = controller.chrome.resumeCard
            let w = controller.resumeCardWindow
            let children = controller.window.childWindows ?? []
            let order = children.map { $0 === controller.overlay ? "overlay" : ($0 === w ? "card" : "page") }
            var topmost = "-"
            if let w, w.isVisible {
                let point = NSPoint(x: w.frame.maxX - 43, y: w.frame.maxY - 37)
                let number = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
                topmost = number == w.windowNumber ? "card" : number == controller.overlay.windowNumber ? "overlay" : "\(number)"
            }
            log("card: page=\(card.flatMap { store.page($0.page)?.name } ?? "-") loading=\(card?.isLoading ?? false) "
                + "summary=\(card?.summary ?? "-") window=\(w.map { NSStringFromRect($0.frame) } ?? "-") visible=\(w?.isVisible ?? false) "
                + "children=\(order) overlayIgnoresMouse=\(controller.overlay.ignoresMouseEvents) topmostAtClose=\(topmost)")
        case "clickcard":
            // A mouse click on the card's × through AppKit (the window's own event path, not the window server's).
            guard let w = app.controller(for: wid)?.resumeCardWindow, w.isVisible else { log("clickcard: no card"); return }
            let point = NSPoint(x: w.frame.width - 43, y: w.frame.height - 37)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    w.sendEvent(event)
                }
            }
            try? await Task.sleep(for: .milliseconds(300))
            log("clickcard: card now \(app.controller(for: wid)?.chrome.resumeCard == nil ? "dismissed" : "still showing")")
        case "mini":
            if let url = URL(string: arg) { app.openFromOtherApp(url) }
            log("mini: \(app.miniWindows.count) open")
        case "minikey":
            // Makes the first mini window key, as if clicked.
            app.miniWindows.first?.window.makeKeyAndOrderFront(nil)
        case "promotekey":
            // ⇧⌘↩ through the menu bar, as a key press in the mini window's page would send it.
            let window = app.keyMiniWindow?.window
            if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
                                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window?.windowNumber ?? 0,
                                            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) {
                log("promotekey: keyMini=\(window != nil) handled=\(NSApp.mainMenu?.performKeyEquivalent(with: event) ?? false) minis=\(app.miniWindows.count)")
            }
        case "promote":
            // ⇧⌘↩ on the mini window in front (or the first one).
            guard let mini = app.keyMiniWindow ?? app.miniWindows.first else { log("promote: no mini window"); return }
            let browser = mini.browser
            app.promote(mini)
            let page = window()?.selectedPageID
            let kept = page.flatMap { app.pool.existing($0) } === browser
            log("promote: minis=\(app.miniWindows.count) selected=\(page.flatMap { store.page($0)?.url.absoluteString } ?? "-") sameBrowser=\(kept)")
        case "levelup":
            await levelUpStep(arg, app)
        case "popup":
            await runPopup(arg, app, wid)
        case "fullscreen":
            // fullscreen on|off: the window's own macOS full screen (not a page's).
            guard let window = app.controller(for: wid)?.window else { log("fullscreen: no window"); return }
            if window.styleMask.contains(.fullScreen) != (arg == "on") { window.toggleFullScreen(nil) }
            try? await Task.sleep(for: .seconds(2))
            log("fullscreen: \(window.styleMask.contains(.fullScreen)) frame=\(NSStringFromRect(window.frame))")
        case "quit":
            NSApp.terminate(nil)
        default:
            if await runSearch(command, arg, app) { break }
            if await runBatch(command, arg, app) { break }
            if runSpaces(command, arg, app) { break }
            if await runFlutter(command, arg, app) { break }
            if await runDevices(command, arg, app) { break }
            if await runToolbox(command, arg, app) { break }
            if await !runSites(command, arg, app), await !runFeature(command, arg, app), !runGroups(command, arg, app), await !runExtensions(command, arg, app) {
                log("unknown step \(command)")
            }
        }
        log("done \(command) \(arg)")
    }
}
