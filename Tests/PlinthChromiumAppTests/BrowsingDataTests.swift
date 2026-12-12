import Foundation
import Testing
@testable import PlinthChromiumApp

@Suite struct BrowsingDataTests {
    @Test func nothingChosenIsEmpty() {
        #expect(BrowsingData(history: false, cookies: false, cache: false).isEmpty)
        #expect(!BrowsingData(history: false, cookies: false, cache: true).isEmpty)
    }

    @Test func theRangeSaysWhereHistoryStarts() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(BrowsingData.Range.lastHour.since(now: now) == now.addingTimeInterval(-3600))
        #expect(BrowsingData.Range.lastDay.since(now: now) == now.addingTimeInterval(-86400))
        #expect(BrowsingData.Range.lastWeek.since(now: now) == now.addingTimeInterval(-7 * 86400))
        #expect(BrowsingData.Range.allTime.since(now: now) == nil)
    }
}
