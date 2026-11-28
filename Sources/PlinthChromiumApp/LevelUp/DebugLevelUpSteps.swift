import AppKit
import PlinthLoyalty

/// Scripted checks for the level-up card (see DebugSteps.swift):
///
///   levelup [n] [from m] [still] · levelup click <x> <y from top> · levelup share · levelup dismiss ·
///   levelup state · levelup live · levelup resign
///
/// `levelup [n]` previews level n (the next one by default) in the window in front, as a jump from m:
/// nothing is claimed or earned. `live` runs the real announcement on a scratch profile
/// (`PLINTH_STORAGE`) as if Plinth were the active app, which a background launch never is.
@MainActor
extension DebugSteps {
    static func levelUpStep(_ arg: String, _ app: ChromiumApp) async {
        guard let loyalty = app.loyalty else { log("levelup: loyalty is not set up"); return }
        let words = arg.split(separator: " ").map(String.init)
        switch words.first {
        case "state":
            levelUpState(app)
        case "dismiss":
            loyalty.cards.dismiss()
            log("levelup: dismissed")
        case "resign":
            loyalty.celebration.appResigned()
            levelUpState(app)
        case "live":
            guard app.isScratchProfile else { log("levelup live: only on a scratch profile"); return }
            loyalty.assumesActive = true
            app.announceLevelUpIfPossible()
            levelUpState(app)
        case "share":
            guard let showing = loyalty.celebration.showing, let view = loyalty.cards.window?.contentView else { log("levelup share: no card"); return }
            loyalty.cards.share(showing.news, isPreview: showing.isPreview, from: view)
            log("levelup: share sheet asked for")
        case "click":
            // A mouse click through AppKit on the card, `y` measured from its top.
            let at = words.dropFirst().compactMap { Double($0) }
            guard at.count == 2, let card = loyalty.cards.window else { log("levelup click: no card"); return }
            let point = NSPoint(x: at[0], y: card.frame.height - at[1])
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: card.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    card.sendEvent(event)
                }
            }
            try? await Task.sleep(for: .milliseconds(500))
            levelUpState(app)
        default:
            var numbers = words
            loyalty.cards.forcesStill = numbers.contains("still")
            numbers.removeAll { $0 == "still" || $0 == "from" }
            let values = numbers.compactMap { Int($0) }
            let level = LoyaltyLevel.level(number: values.first ?? loyalty.engine.totals.level.number + 1)
            let previous = values.count > 1 ? values[1] : level.number - 1
            guard let window = (app.frontBrowserController ?? app.keyController)?.windowID else { log("levelup: no window"); return }
            loyalty.celebration.preview(LevelUpNews(level: level, previous: previous), in: window)
            loyalty.cards.forcesStill = false
            levelUpState(app)
        }
    }

    private static func levelUpState(_ app: ChromiumApp) {
        guard let loyalty = app.loyalty else { return }
        let showing = loyalty.celebration.showing
        let card = loyalty.cards.window
        let controller = showing.flatMap { app.controller(for: $0.window) }
        let order = controller?.window.childWindows?.map { child in
            child === controller?.overlay ? "overlay" : child === card ? "levelup" : child === controller?.resumeCardWindow ? "resume" : "page"
        } ?? []
        let page = controller.map { $0.window.convertToScreen($0.geometry.pageFrame(in: $0.window.contentView?.bounds.size ?? $0.window.frame.size)) }
        log("levelup: points=\(loyalty.engine.totals.points) level=\(loyalty.engine.totals.level.number) "
            + "acknowledged=\(loyalty.engine.acknowledgedLevel) "
            + "showing=\(showing.map { "\($0.news.title) (from \($0.news.previous), preview=\($0.isPreview))" } ?? "-") "
            + "card=\(card.map { NSStringFromRect($0.frame) } ?? "-") page=\(page.map { NSStringFromRect($0) } ?? "-") "
            + "visible=\(card?.isVisible ?? false) canBecomeKey=\(card?.canBecomeKey ?? false) isKey=\(card?.isKeyWindow ?? false) "
            + "keyWindow=\(NSApp.keyWindow.map { String(describing: type(of: $0)) } ?? "-") appActive=\(NSApp.isActive) children=\(order)")
    }
}
