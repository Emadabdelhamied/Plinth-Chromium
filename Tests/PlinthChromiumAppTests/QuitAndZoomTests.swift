import Testing
@testable import PlinthChromiumApp

@Suite struct QuitHoldTests {
    @Test func onlyTheKeyWaits() {
        #expect(QuitHold.waits(setting: true, isKeyDown: true, commandHeld: true))
        // The menu clicked with the mouse, or picked with Return, quits at once.
        #expect(!QuitHold.waits(setting: true, isKeyDown: false, commandHeld: true))
        #expect(!QuitHold.waits(setting: true, isKeyDown: true, commandHeld: false))
        #expect(!QuitHold.waits(setting: false, isKeyDown: true, commandHeld: true))
    }

    @Test func holdingQuits() {
        var hold = QuitHold()
        let started = hold.press(at: 10, isRepeat: false)
        #expect(started)
        let again = hold.press(at: 10.5, isRepeat: true)
        #expect(!again)
        let quits = hold.finish(at: 10 + QuitHold.duration, commandDown: true)
        #expect(quits)
    }

    @Test func aTapDoesNot() {
        var hold = QuitHold()
        _ = hold.press(at: 0, isRepeat: false)
        hold.release()
        let quits = hold.finish(at: QuitHold.duration, commandDown: true)
        #expect(!quits)
    }

    @Test func norDoesLettingCommandGoUnheard() {
        var hold = QuitHold()
        _ = hold.press(at: 0, isRepeat: false)
        let quits = hold.finish(at: QuitHold.duration, commandDown: false)
        #expect(!quits)
    }

    @Test func anEarlierPressDoesNotCountForALaterOne() {
        var hold = QuitHold()
        _ = hold.press(at: 0, isRepeat: false)
        hold.release()
        _ = hold.press(at: 0.6, isRepeat: false)
        let early = hold.finish(at: 1, commandDown: true)
        #expect(!early)
        let due = hold.finish(at: 0.6 + QuitHold.duration, commandDown: true)
        #expect(due)
    }

    @Test func aRepeatNeverStartsAHold() {
        var hold = QuitHold()
        let started = hold.press(at: 0, isRepeat: true)
        #expect(!started)
    }
}

@Suite struct DefaultZoomFollowTests {
    private func follow(_ current: Double, started: Double = 0, past: [Double], to new: Double) -> Double? {
        ChromiumPreferences.zoomToFollow(current: current, chromiumDefault: started, past: past, new: new)
    }

    @Test func pagesNobodyZoomedFollow() {
        #expect(follow(0, past: [0], to: 2) == 2)
        // One already moved by an earlier change follows the next.
        #expect(follow(2, past: [0, 2], to: -1) == -1)
        // Back to the level Chromium started with.
        #expect(follow(2, past: [2], to: 0) == 0)
    }

    @Test func zoomedPagesAreLeftAlone() {
        #expect(follow(0.5, past: [0], to: 2) == nil)
        #expect(follow(2, past: [0], to: 2) == nil)
    }

    @Test func nothingMovesUntilTheSettingChanges() {
        #expect(follow(0, past: [], to: 0) == nil)
        #expect(follow(1.5, past: [], to: 0) == nil)
    }
}
