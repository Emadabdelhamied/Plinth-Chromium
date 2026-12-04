import Foundation
import Testing
import PlinthModel
@testable import PlinthChromiumApp

@Suite struct TabSwitcherTests {
    func page(_ name: String, usedSecondsAgo: Double) -> Page {
        Page(url: URL(string: "https://\(name).example/")!, name: name,
             usage: Usage(at: Date(timeIntervalSinceNow: -usedSecondsAgo)))
    }

    @Test func pagesComeInUseOrderWithTheCurrentOneFirst() {
        let a = page("a", usedSecondsAgo: 30), b = page("b", usedSecondsAgo: 10), c = page("c", usedSecondsAgo: 20)
        #expect(RecentSwitch.order([a, b, c], current: nil) == [b.id, c.id, a.id])
        // The page on screen leads even if something else was used more recently (a pin chosen in another window).
        #expect(RecentSwitch.order([a, b, c], current: a.id) == [a.id, b.id, c.id])
        let many = (0..<8).map { page("p\($0)", usedSecondsAgo: Double($0)) }
        #expect(RecentSwitch.order(many, current: nil).count == RecentSwitch.limit)
    }

    @Test func aPressGoesToThePageBeforeAndWrapsRound() throws {
        let ids = [PageID(), PageID(), PageID()]
        var state = try #require(RecentSwitch(pages: ids, current: ids[0], backwards: false))
        #expect(state.target == ids[1])
        state.step(backwards: false)
        #expect(state.target == ids[2])
        state.step(backwards: false)
        #expect(state.target == ids[0])
        state.step(backwards: true)
        #expect(state.target == ids[2])
        // ⌃⇧Tab starts at the oldest.
        #expect(RecentSwitch(pages: ids, current: ids[0], backwards: true)?.target == ids[2])
    }

    @Test func onHomeTheFirstPageIsTheTarget() throws {
        let ids = [PageID(), PageID()]
        #expect(try #require(RecentSwitch(pages: ids, current: nil, backwards: false)).target == ids[0])
        // With only the page on screen there is nowhere to go.
        #expect(RecentSwitch(pages: [ids[0]], current: ids[0], backwards: false) == nil)
        #expect(RecentSwitch(pages: [], current: nil, backwards: false) == nil)
    }
}
