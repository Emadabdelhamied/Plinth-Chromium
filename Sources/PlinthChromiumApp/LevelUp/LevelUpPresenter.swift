import Foundation
import PlinthLoyalty
import PlinthModel

// When a level-up is celebrated. A level stays waiting in the ledger until its card has really been
// seen: on screen, for a moment, in an ordinary browser window of the active app. Nothing is lost to a
// level reached at launch, behind Settings, in front of a private window or with no window open.

/// A level-up to celebrate: the level reached and the one last celebrated, so a jump of several levels
/// gets one card that names everything it unlocked.
struct LevelUpNews: Equatable {
    var level: LoyaltyLevel
    var previous: Int

    var unlocks: [LoyaltyColourway] {
        // Level 1's Sunrise is always there, so it is never an unlock.
        LoyaltyColourway.all.filter { $0.unlockLevel > max(previous, 1) && $0.unlockLevel <= level.number }
    }

    /// The newest colourway unlocked, whose icon the card shows.
    var colourway: LoyaltyColourway { unlocks.last ?? .sunrise }

    var title: String { "Level \(level.number) — \(level.name)" }

    var unlockText: String {
        let names = unlocks.map(\.name)
        guard let last = names.last else { return "Keep going." }
        if names.count == 1 { return "\(last) app icon and accent unlocked." }
        return "\(names.dropLast().joined(separator: ", ")) and \(last) app icons and accents unlocked."
    }
}

/// Where the person is while a level-up waits.
struct LevelUpMoment: Equatable {
    struct Front: Equatable {
        var window: WindowID
        var isPrivate = false
        var isOnScreen = true
        /// Something else has their attention here: a panel, a peek, the welcome guide, a full-screen page.
        var isBusy = false
    }

    /// The first minute of the first run, when what already exists is credited without a card.
    var isQuiet = false
    var appIsActive = true
    /// The browser window in front; nil with no window, or while another window (Settings, a mini window) is.
    var front: Front?
}

enum LevelUpDecision: Equatable {
    case nothing
    case acknowledgeSilently
    case wait
    case show(in: WindowID)

    static func decide(isWaiting: Bool, moment: LevelUpMoment) -> LevelUpDecision {
        guard isWaiting else { return .nothing }
        if moment.isQuiet { return .acknowledgeSilently }
        guard moment.appIsActive, let front = moment.front, !front.isPrivate, front.isOnScreen, !front.isBusy else { return .wait }
        return .show(in: front.window)
    }
}

/// Puts the card on screen and takes it away (LevelUpCards in the app, a recorder in the tests).
@MainActor protocol LevelUpDisplay: AnyObject {
    func present(_ news: LevelUpNews, in window: WindowID, isPreview: Bool)
    func remove(animated: Bool)
}

/// Shows one card per level-up and claims the level once it has been seen.
@MainActor final class LevelUpPresenter {
    struct Showing: Equatable {
        var news: LevelUpNews
        var window: WindowID
        /// A scripted preview never touches the ledger.
        var isPreview: Bool
    }

    private(set) var showing: Showing?
    var moment: () -> LevelUpMoment = { LevelUpMoment(appIsActive: false) }

    private let engine: LoyaltyEngine
    private let display: LevelUpDisplay
    /// How long a card must be up before the level counts as told.
    private let seenAfter: Duration
    private var seenTask: Task<Void, Never>?

    init(engine: LoyaltyEngine, display: LevelUpDisplay, seenAfter: Duration = .seconds(2)) {
        self.engine = engine
        self.display = display
        self.seenAfter = seenAfter
    }

    private var isWaiting: Bool { engine.isEnabled && engine.totals.level.number > engine.acknowledgedLevel }

    /// The card up now shows a level the ledger has not been told about yet.
    private var isUnseen: Bool {
        guard let showing, !showing.isPreview else { return false }
        return showing.news.level.number > engine.acknowledgedLevel
    }

    /// Call freely: after points change, on activation and on the tick.
    func announce() {
        switch LevelUpDecision.decide(isWaiting: isWaiting, moment: moment()) {
        case .nothing, .wait:
            // Points switched off take an unclaimed card with them.
            if !engine.isEnabled, showing?.isPreview == false { remove() }
        case .acknowledgeSilently:
            _ = engine.claimLevelUp()
        case .show(let window):
            let level = engine.totals.level
            if let showing, !showing.isPreview, showing.news.level.number >= level.number { return }
            present(Showing(news: LevelUpNews(level: level, previous: engine.acknowledgedLevel), window: window, isPreview: false))
        }
    }

    /// Shows a card for any level without claiming or earning anything.
    func preview(_ news: LevelUpNews, in window: WindowID) {
        present(Showing(news: news, window: window, isPreview: true))
    }

    /// The card has been up for a moment: it counts if its window is still in front. If not, it is taken
    /// down and the level goes on waiting.
    func confirmSeen() {
        guard isUnseen, let showing else { return }
        if LevelUpDecision.decide(isWaiting: true, moment: moment()) == .show(in: showing.window) {
            _ = engine.claimLevelUp()
        } else {
            remove()
        }
    }

    /// The person acted on the card (any of its buttons), so they have certainly seen it.
    func acknowledge() {
        guard isUnseen else { return }
        _ = engine.claimLevelUp()
    }

    /// The card's own time ran out.
    func timedOut() {
        confirmSeen()
        remove()
    }

    /// Plinth stopped being the active app. A card nobody has had time to see comes back later.
    func appResigned() {
        if isUnseen { remove() }
    }

    /// Its window is closing: the card goes with it, at once.
    func windowClosing(_ window: WindowID) {
        if showing?.window == window { remove(animated: false) }
    }

    func remove(animated: Bool = true) {
        seenTask?.cancel()
        seenTask = nil
        guard showing != nil else { return }
        showing = nil
        display.remove(animated: animated)
    }

    private func present(_ next: Showing) {
        remove()
        showing = next
        display.present(next.news, in: next.window, isPreview: next.isPreview)
        guard !next.isPreview else { return }
        seenTask = Task { @MainActor [weak self, seenAfter] in
            try? await Task.sleep(for: seenAfter)
            if !Task.isCancelled { self?.confirmSeen() }
        }
    }
}
