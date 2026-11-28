import Foundation
import Testing
import PlinthLoyalty
import PlinthModel
@testable import PlinthChromiumApp

private let window = WindowID()
private let otherWindow = WindowID()
private let inFront = LevelUpMoment(front: .init(window: window))

@Suite struct LevelUpNewsTests {
    @Test func oneLevelNamesWhatItUnlocked() {
        let news = LevelUpNews(level: .level(number: 3), previous: 2)
        #expect(news.title == "Level 3 — Column")
        #expect(news.unlocks.map(\.id) == ["meadow"])
        #expect(news.colourway == .meadow)
        #expect(news.unlockText == "Meadow app icon and accent unlocked.")
    }

    @Test func severalLevelsAtOnceNameEverythingOnOneCard() {
        let two = LevelUpNews(level: .level(number: 3), previous: 1)
        #expect(two.unlockText == "Dusk and Meadow app icons and accents unlocked.")
        let three = LevelUpNews(level: .level(number: 4), previous: 1)
        #expect(three.unlockText == "Dusk, Meadow and Ember app icons and accents unlocked.")
        #expect(three.colourway == .ember)
    }

    @Test func eachLevelAfterTheFirstUnlocksOneColourway() {
        for level in LoyaltyLevel.all.dropFirst() {
            #expect(LevelUpNews(level: level, previous: level.number - 1).unlocks.map(\.unlockLevel) == [level.number])
        }
        // Sunrise is always there, so level 1 unlocks nothing.
        #expect(LevelUpNews(level: .level(number: 1), previous: 0).unlocks.isEmpty)
    }
}

@Suite struct LevelUpDecisionTests {
    private func decide(_ moment: LevelUpMoment, isWaiting: Bool = true) -> LevelUpDecision {
        LevelUpDecision.decide(isWaiting: isWaiting, moment: moment)
    }

    @Test func nothingWaitingShowsNothing() {
        #expect(decide(inFront, isWaiting: false) == .nothing)
    }

    @Test func anOrdinaryWindowInFrontOfTheActiveAppShowsTheCard() {
        #expect(decide(inFront) == .show(in: window))
    }

    @Test func theFirstRunsQuietMinuteAcknowledgesWithoutACard() {
        var moment = inFront
        moment.isQuiet = true
        #expect(decide(moment) == .acknowledgeSilently)
        // Even before any window is up, as at the very first launch.
        #expect(decide(LevelUpMoment(isQuiet: true, appIsActive: false)) == .acknowledgeSilently)
    }

    @Test func itWaitsForTheAppAndAnOrdinaryWindow() {
        var inactive = inFront
        inactive.appIsActive = false
        #expect(decide(inactive) == .wait)
        #expect(decide(LevelUpMoment()) == .wait)   // no window, or Settings in front
        #expect(decide(LevelUpMoment(front: .init(window: window, isPrivate: true))) == .wait)
        #expect(decide(LevelUpMoment(front: .init(window: window, isOnScreen: false))) == .wait)
        #expect(decide(LevelUpMoment(front: .init(window: window, isBusy: true))) == .wait)
    }
}

@MainActor private final class RecordingDisplay: LevelUpDisplay {
    var presented: [(news: LevelUpNews, window: WindowID, isPreview: Bool)] = []
    var removals = 0
    func present(_ news: LevelUpNews, in window: WindowID, isPreview: Bool) { presented.append((news, window, isPreview)) }
    func remove(animated: Bool) { removals += 1 }
}

/// A presenter over an in-memory ledger, at a moment the test sets.
@MainActor private final class Stage {
    let engine = LoyaltyEngine(deviceID: "test", platform: .mac, fileURL: nil)
    let display = RecordingDisplay()
    let presenter: LevelUpPresenter
    var moment = inFront

    init() {
        // An hour, so the card counts as seen only when a test says so.
        presenter = LevelUpPresenter(engine: engine, display: display, seenAfter: .seconds(3600))
        presenter.moment = { [unowned self] in self.moment }
    }

    /// Points from another device's ledger, enough for `level`.
    func reach(_ level: Int) {
        let days = (LoyaltyLevel.level(number: level).threshold + 99) / 100
        var awards: [String: Int] = [:]
        for n in 0..<days { awards[String(format: "day:2025-%02d-%02d", n / 28 + 1, n % 28 + 1)] = 100 }
        engine.ingest([LoyaltyLedger(deviceID: "phone", platform: .ios, awards: awards).encoded()])
        #expect(engine.totals.level.number == level)
    }
}

@MainActor @Suite struct LevelUpPresenterTests {
    @Test func aLevelUpIsShownOnceAndClaimedWhenSeen() {
        let stage = Stage()
        stage.presenter.announce()
        #expect(stage.display.presented.isEmpty)
        stage.reach(2)
        stage.presenter.announce()
        stage.presenter.announce()   // the next tick does not rebuild the card
        #expect(stage.display.presented.count == 1)
        #expect(stage.engine.acknowledgedLevel == 1)
        stage.presenter.confirmSeen()
        #expect(stage.engine.acknowledgedLevel == 2)
        #expect(stage.presenter.showing != nil)   // still up until its time runs out
        stage.presenter.timedOut()
        stage.presenter.announce()
        #expect(stage.presenter.showing == nil)
        #expect(stage.display.presented.count == 1)
    }

    @Test func aLevelEarnedWithNoWindowOrBehindAPrivateOneIsShownLater() {
        let stage = Stage()
        stage.reach(2)
        for moment in [LevelUpMoment(), LevelUpMoment(front: .init(window: otherWindow, isPrivate: true)),
                       LevelUpMoment(appIsActive: false, front: .init(window: window))] {
            stage.moment = moment
            stage.presenter.announce()
        }
        #expect(stage.display.presented.isEmpty)
        #expect(stage.engine.acknowledgedLevel == 1)
        stage.moment = inFront
        stage.presenter.announce()
        #expect(stage.display.presented.map(\.window) == [window])
    }

    @Test func aCardTakenAwayBeforeItWasSeenComesBack() {
        let stage = Stage()
        stage.reach(2)
        stage.presenter.announce()
        stage.presenter.appResigned()
        #expect(stage.presenter.showing == nil)
        stage.presenter.announce()
        // The person moved to a private window before the card had its moment.
        stage.moment = LevelUpMoment(front: .init(window: otherWindow, isPrivate: true))
        stage.presenter.confirmSeen()
        #expect(stage.presenter.showing == nil)
        stage.moment = inFront
        stage.presenter.announce()
        stage.presenter.windowClosing(window)
        #expect(stage.engine.acknowledgedLevel == 1)
        stage.presenter.announce()
        #expect(stage.display.presented.count == 4)
    }

    @Test func aSeenCardStaysWhenTheAppResignsAndDoesNotReturn() {
        let stage = Stage()
        stage.reach(2)
        stage.presenter.announce()
        stage.presenter.confirmSeen()
        stage.presenter.appResigned()
        #expect(stage.presenter.showing != nil)
        stage.presenter.windowClosing(window)
        stage.presenter.announce()
        #expect(stage.display.presented.count == 1)
    }

    @Test func actingOnTheCardClaimsItAtOnce() {
        let stage = Stage()
        stage.reach(2)
        stage.presenter.announce()
        stage.presenter.acknowledge()
        stage.presenter.remove()
        stage.presenter.announce()
        #expect(stage.engine.acknowledgedLevel == 2)
        #expect(stage.display.presented.count == 1)
    }

    @Test func severalLevelsAtOnceShowOneCard() {
        let stage = Stage()
        stage.reach(4)
        stage.presenter.announce()
        stage.presenter.confirmSeen()
        stage.presenter.announce()
        #expect(stage.display.presented.map(\.news) == [LevelUpNews(level: .level(number: 4), previous: 1)])
        #expect(stage.engine.acknowledgedLevel == 4)
    }

    @Test func aHigherLevelReplacesAnUnseenCardAndKeepsItsUnlocks() {
        let stage = Stage()
        stage.reach(2)
        stage.presenter.announce()
        stage.reach(3)
        stage.presenter.announce()
        #expect(stage.display.presented.last?.news == LevelUpNews(level: .level(number: 3), previous: 1))
        stage.presenter.confirmSeen()
        stage.reach(4)
        stage.presenter.announce()
        #expect(stage.display.presented.last?.news == LevelUpNews(level: .level(number: 4), previous: 3))
    }

    @Test func theQuietMinuteShowsNothingThenOrLater() {
        let stage = Stage()
        stage.moment.isQuiet = true
        stage.reach(3)
        stage.presenter.announce()
        stage.moment.isQuiet = false
        stage.presenter.announce()
        #expect(stage.display.presented.isEmpty)
        #expect(stage.engine.acknowledgedLevel == 3)
    }

    @Test func aPreviewNeverTouchesTheLedger() {
        let stage = Stage()
        stage.reach(2)
        stage.presenter.preview(LevelUpNews(level: .level(number: 5), previous: 4), in: window)
        stage.presenter.confirmSeen()
        stage.presenter.acknowledge()
        stage.presenter.timedOut()
        #expect(stage.engine.acknowledgedLevel == 1)
        #expect(stage.engine.totals.level.number == 2)
        #expect(stage.display.presented.map(\.isPreview) == [true])
    }

    @Test func switchingPointsOffTakesAnUnseenCardAway() {
        let stage = Stage()
        stage.reach(2)
        stage.presenter.announce()
        stage.engine.isEnabled = false
        stage.presenter.announce()
        #expect(stage.presenter.showing == nil)
        stage.engine.isEnabled = true
        #expect(stage.engine.acknowledgedLevel == 1)
    }
}
