import CoreGraphics
import PlinthModel
import Testing
@testable import PlinthChromiumApp

private final class FakePopup {}

@Suite struct PopupStacksTests {
    @Test func theNewestPopupOfTheFirstShownPageWithOneIsOnTop() {
        var stacks = PopupStacks<FakePopup>()
        let (a, b, first, second) = (PageID(), PageID(), FakePopup(), FakePopup())
        #expect(stacks.top(among: [a, b]) == nil)
        stacks.push(first, for: b)
        stacks.push(second, for: b)
        #expect(stacks.top(among: [a, b]) === second)
        #expect(stacks.top(among: [a]) == nil)
        let third = FakePopup()
        stacks.push(third, for: a)
        #expect(stacks.top(among: [a, b]) === third)
    }

    @Test func closingTheTopShowsTheOneUnderItAndAPopupUnderneathCanCloseItself() {
        var stacks = PopupStacks<FakePopup>()
        let page = PageID()
        let (first, second, third) = (FakePopup(), FakePopup(), FakePopup())
        [first, second, third].forEach { stacks.push($0, for: page) }
        #expect(stacks.remove(third) == page)
        #expect(stacks.top(among: [page]) === second)
        stacks.remove(first)
        #expect(stacks.top(among: [page]) === second)
        stacks.remove(second)
        #expect(!stacks.has(page))
        #expect(stacks.remove(second) == nil)
    }

    @Test func aClosingPageTakesOnlyItsOwnPopups() {
        var stacks = PopupStacks<FakePopup>()
        let (a, b, mine, other) = (PageID(), PageID(), FakePopup(), FakePopup())
        stacks.push(mine, for: a)
        stacks.push(other, for: b)
        #expect(stacks.opener(of: other) == b)
        #expect(stacks.removeAll(for: a).map(ObjectIdentifier.init) == [ObjectIdentifier(mine)])
        #expect(stacks.all.map(ObjectIdentifier.init) == [ObjectIdentifier(other)])
        #expect(stacks.removeAll().count == 1)
        #expect(stacks.all.isEmpty)
    }
}

@Suite struct PopupLayoutTests {
    private let area = CGSize(width: 1000, height: 700)

    @Test func theCardIsFourFifthsWideNearlyFullHeightAndCentred() {
        let card = PopupLayout.cardFrame(in: area)
        #expect(card == CGRect(x: 100, y: 16, width: 800, height: 668))
    }

    @Test func theButtonsStandRightOfTheCardInsideTheArea() {
        for size in [area, CGSize(width: 400, height: 300)] {
            let card = PopupLayout.cardFrame(in: size)
            let buttons = PopupLayout.buttonFrames(beside: card)
            #expect(buttons.count == 3)
            #expect(buttons.allSatisfy { $0.minX > card.maxX && $0.maxX <= size.width && $0.maxY <= card.maxY })
            #expect(buttons[0].minY > buttons[1].minY && buttons[1].minY > buttons[2].minY)
        }
    }

    @Test func thePageSitsBelowTheBarInsideTheCard() {
        let card = PopupLayout.cardFrame(in: area)
        let page = PopupLayout.pageFrame(inCard: card)
        #expect(card.contains(page))
        #expect(page.maxY == card.maxY - PopupLayout.barHeight - PopupLayout.pageInset)
    }

    @Test func aTinyAreaNeverGivesANegativeSize() {
        let card = PopupLayout.cardFrame(in: CGSize(width: 40, height: 20))
        #expect(card.size.width == 0 && card.size.height == 0)
        #expect(PopupLayout.pageFrame(inCard: card).size == .zero)
    }
}
