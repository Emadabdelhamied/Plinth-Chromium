import CoreGraphics
import Foundation
import Testing
import PlinthSidebar
@testable import PlinthChromiumApp

@Suite struct InspectorPanelTests {
    typealias G = ContentGeometry
    let room = CGRect(x: 8, y: 60, width: 1200, height: 700)

    @Test func thePageShrinksToMakeRoomOnItsRight() {
        let frames = G.inspectorFrames(in: room, areaWidth: room.width, width: nil)
        #expect(frames.tools.width == 480)   // 40% of the page area
        #expect(frames.page.minX == room.minX)
        #expect(frames.divider.minX == frames.page.maxX)
        #expect(frames.divider.width == G.margin)
        #expect(frames.panel.minX == frames.divider.maxX)
        #expect(frames.panel.maxX == room.maxX)
        #expect(frames.page.height == room.height && frames.panel.height == room.height)
        #expect(frames.room == room)
    }

    @Test func theHeaderSitsAboveTheTools() {
        let frames = G.inspectorFrames(in: room, areaWidth: room.width, width: nil)
        #expect(frames.header.height == G.inspectorHeaderHeight)
        #expect(frames.header.maxY == room.maxY)
        #expect(frames.tools.maxY == frames.header.minY)
        #expect(frames.tools.minY == room.minY)
        #expect(frames.header.width == frames.tools.width)
    }

    @Test func aRememberedWidthIsKeptWithinBothMinimums() {
        #expect(G.inspectorFrames(in: room, areaWidth: room.width, width: 500).panel.width == 500)
        #expect(G.inspectorFrames(in: room, areaWidth: room.width, width: 40).panel.width == G.inspectorMinWidth)
        #expect(G.inspectorFrames(in: room, areaWidth: room.width, width: 5000).page.width == G.inspectedPageMinWidth)
    }

    @Test func aRoomTooNarrowForBothIsShared() {
        let narrow = CGRect(x: 0, y: 0, width: 408, height: 500)
        let frames = G.inspectorFrames(in: narrow, areaWidth: 824, width: nil)
        #expect(frames.page.width == 200)
        #expect(frames.panel.width == 200)
    }

    @Test func nothingGoesNegative() {
        let frames = G.inspectorFrames(in: CGRect(x: 0, y: 0, width: 4, height: 10), areaWidth: 4, width: nil)
        #expect(frames.page.size.width >= 0 && frames.panel.size.width >= 0 && frames.tools.size.height >= 0)
    }

    @Test func inASplitOnlyTheInspectedPaneGivesUpRoom() {
        let size = CGSize(width: 1600, height: 900)
        let g = G(layout: .dock)
        let (left, right) = g.splitFrames(in: size, fraction: 0.5)
        let frames = G.inspectorFrames(in: left, areaWidth: g.pageFrame(in: size).width, width: nil)
        #expect(frames.panel.maxX == left.maxX)
        #expect(frames.panel.maxX < right.minX)
    }

    @Test func draggingTheLeftEdgeGivesTheWidthItLeaves() {
        let frames = G.inspectorFrames(in: room, areaWidth: room.width, width: 500)
        #expect(G.inspectorWidth(forEdgeAt: frames.divider.midX, in: room) == 500)
        #expect(G.inspectorWidth(forEdgeAt: room.maxX, in: room) == G.inspectorMinWidth)
        #expect(G.inspectorWidth(forEdgeAt: room.minX, in: room) == room.width - G.margin - G.inspectedPageMinWidth)
    }

    @MainActor
    @Test func theWidthIsRemembered() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("inspector-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(ShellPreferences().inspectorWidth == nil)
        ShellPreferencesStore(directory: dir).update { $0.inspectorWidth = 512 }
        #expect(ShellPreferencesStore(directory: dir).value.inspectorWidth == 512)
    }
}
