import CoreGraphics
import PlinthModel

// Scripted popups (window.open, sign-in windows) show as a card inside the window, as in Arc. What counts
// as a popup is PeekRules' business; this is which popup a window shows and where. Pure, so it can be tested.

/// The open popups, kept by the page that opened them. A popup opened by a popup stacks on the same page,
/// so closing it shows the one under it (replacing would close that one's opener).
struct PopupStacks<Item: AnyObject> {
    private var stacks: [PageID: [Item]] = [:]

    var all: [Item] { stacks.values.flatMap { $0 } }

    mutating func push(_ item: Item, for opener: PageID) { stacks[opener, default: []].append(item) }

    /// The popup to show for the pages on screen, the first of them that has one winning.
    func top(among pages: [PageID]) -> Item? {
        for page in pages { if let item = stacks[page]?.last { return item } }
        return nil
    }

    func opener(of item: Item) -> PageID? {
        stacks.first { $0.value.contains { $0 === item } }?.key
    }

    func has(_ page: PageID) -> Bool { stacks[page] != nil }

    /// Takes one popup out, wherever it is in its stack. Returns the page it belonged to.
    @discardableResult
    mutating func remove(_ item: Item) -> PageID? {
        guard let page = opener(of: item) else { return nil }
        stacks[page]?.removeAll { $0 === item }
        if stacks[page]?.isEmpty == true { stacks[page] = nil }
        return page
    }

    /// Takes all of a page's popups out, for closing with it.
    mutating func removeAll(for page: PageID) -> [Item] { stacks.removeValue(forKey: page) ?? [] }

    mutating func removeAll() -> [Item] {
        defer { stacks = [:] }
        return all
    }
}

/// Where the popup card, its page and its buttons sit within the page area, in AppKit coordinates
/// (origin bottom-left, relative to the area).
enum PopupLayout {
    static let margin: CGFloat = 16
    static let sideMargin: CGFloat = 8
    static let buttonSize: CGFloat = 32
    static let buttonGap: CGFloat = 12
    static let barHeight: CGFloat = 40
    static let pageInset: CGFloat = 6
    static let pageRadius: CGFloat = 8
    static let cardRadius: CGFloat = 14
    /// The card's share of the area's width.
    static let widthShare: CGFloat = 0.8

    /// Centred, nearly full height, leaving room on the right for the buttons.
    static func cardFrame(in area: CGSize) -> CGRect {
        let room = area.width - 2 * (buttonSize + buttonGap + sideMargin)
        let width = max(0, min(area.width * widthShare, room)).rounded()
        let height = max(0, area.height - 2 * margin)
        return CGRect(x: ((area.width - width) / 2).rounded(), y: ((area.height - height) / 2).rounded(), width: width, height: height)
    }

    /// The popup's page: the card below its bar, inset on every side.
    static func pageFrame(inCard card: CGRect) -> CGRect {
        CGRect(x: card.minX + pageInset, y: card.minY + pageInset,
               width: max(0, card.width - 2 * pageInset), height: max(0, card.height - barHeight - 2 * pageInset))
    }

    /// Close, open as a page and open in split view, top to bottom, right of the card.
    static func buttonFrames(beside card: CGRect) -> [CGRect] {
        (0..<3).map { index in
            CGRect(x: card.maxX + buttonGap, y: card.maxY - buttonSize - CGFloat(index) * (buttonSize + 8),
                   width: buttonSize, height: buttonSize)
        }
    }
}
