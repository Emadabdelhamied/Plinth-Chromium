import CoreGraphics
import Foundation
import Testing
@testable import PlinthChromiumApp

@Suite struct DeviceFrameTests {
    @Test func everyDeviceHasItsOwnID() {
        let ids = DeviceProfile.all.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(!ids.contains(DeviceProfile.customID))
        #expect(DeviceProfile.named("iphone-16")?.width == 393)
        #expect(DeviceProfile.named("nothing") == nil)
    }

    @Test func phonesAndTabletsLookLikeTheirPlatform() throws {
        let iPhone = try #require(DeviceProfile.named("iphone-16")?.userAgent)
        #expect(iPhone.agent.contains("iPhone") && iPhone.platform == "iPhone")
        let iPad = try #require(DeviceProfile.named("ipad-air")?.userAgent)
        #expect(iPad.agent.contains("iPad") && iPad.platform == "iPad")
        let pixel = try #require(DeviceProfile.named("pixel-8")?.userAgent)
        #expect(pixel.agent.contains("Android") && pixel.agent.contains("Pixel 8") && pixel.agent.contains("Mobile"))
        let tablet = try #require(DeviceProfile.named("pixel-tablet")?.userAgent)
        #expect(!tablet.agent.contains("Mobile"))
        #expect(DeviceProfile.named("laptop")?.userAgent == nil)
        #expect(DeviceProfile.named("laptop")?.isMobile == false)
    }

    @Test func customSizesPickTheirKindFromTheSize() {
        #expect(DeviceProfile.custom(width: 360, height: 640, platform: .android).kind == .phone)
        #expect(DeviceProfile.custom(width: 800, height: 1280, platform: .iOS).kind == .tablet)
        #expect(DeviceProfile.custom(width: 1440, height: 900, platform: .desktop).kind == .desktop)
        #expect(DeviceProfile.custom(width: 360, height: 640, platform: .desktop).scaleFactor == 1)
    }

    @Test func landscapeSwapsTheSides() {
        var state = DeviceFrameState(profileID: "iphone-16")
        #expect(state.profile.width == 393 && state.profile.height == 852)
        state.landscape = true
        #expect(state.profile.width == 852 && state.profile.height == 393)
        state.profileID = DeviceProfile.customID
        state.customWidth = 500
        state.customHeight = 700
        #expect(state.profile.width == 700 && state.profile.height == 500)
        // An unknown ID (a device since removed) still shows something.
        #expect(DeviceFrameState(profileID: "gone").profile.id == DeviceProfile.all[1].id)
    }

    @Test func aDeviceThatFitsIsShownAtFullSize() throws {
        let phone = try #require(DeviceProfile.named("iphone-se"))
        let stage = CGRect(x: 0, y: 0, width: 1200, height: 900)
        let (screen, scale) = DeviceLayout.place(phone, in: stage)
        #expect(scale == 1)
        #expect(screen.size == CGSize(width: 375, height: 667))
        // Centred across, and between the room kept for the toolbar above and the bar below.
        #expect(abs(screen.midX - stage.midX) <= 1)
        let roomMidY = stage.minY + DeviceLayout.bottomRoom + (stage.height - DeviceLayout.topRoom - DeviceLayout.bottomRoom) / 2
        #expect(abs(screen.midY - roomMidY) <= 1)
    }

    @Test func aDeviceTooBigIsScaledDownInWholePercents() throws {
        let tablet = try #require(DeviceProfile.named("ipad-pro-13"))
        let stage = CGRect(x: 10, y: 20, width: 1000, height: 700)
        let (screen, scale) = DeviceLayout.place(tablet, in: stage)
        #expect(scale < 1)
        #expect(abs(scale * 100 - (scale * 100).rounded()) < 0.000_001)
        // The device and its bezel fit inside the room left for it.
        let b = tablet.bezel
        #expect(screen.height + 2 * b <= stage.height - DeviceLayout.topRoom - DeviceLayout.bottomRoom + 1)
        #expect(screen.minX - b >= stage.minX + DeviceLayout.sideRoom - 1)
        #expect(screen.width == (CGFloat(tablet.width) * scale).rounded())
    }

    @Test func aTinyStageKeepsTheSmallestScale() throws {
        let tablet = try #require(DeviceProfile.named("ipad-pro-13"))
        let (_, scale) = DeviceLayout.place(tablet, in: CGRect(x: 0, y: 0, width: 200, height: 200))
        #expect(scale == DeviceLayout.smallestScale)
    }

    @Test func theFirstEmulationSendsEverythingAndReloadsForPhones() {
        let state = DeviceFrameState(profileID: "pixel-8")
        let emulation = DeviceEmulation(state: state, scale: 0.8)
        let (calls, reload) = emulation.calls(from: nil)
        let methods = calls.map(\.0)
        #expect(methods == ["Emulation.setUserAgentOverride", "Emulation.setTouchEmulationEnabled",
                            "Emulation.setEmitTouchEventsForMouse", "Emulation.setEmulatedMedia",
                            "Emulation.setDeviceMetricsOverride"])
        #expect(reload)
        let metrics = calls.last!.1
        #expect(metrics["width"] as? Int == 412)
        #expect(metrics["deviceScaleFactor"] as? Double == 2.625)
        #expect(metrics["mobile"] as? Bool == true)
        #expect(metrics["scale"] as? Double == Double(CGFloat(0.8)))
        #expect(calls[0].1["platform"] as? String == "Linux armv8l")
    }

    @Test func aDesktopNeedsNoReload() {
        let (_, reload) = DeviceEmulation(state: DeviceFrameState(profileID: "laptop"), scale: 1).calls(from: nil)
        #expect(!reload)
    }

    @Test func onlyWhatChangedIsSentAgain() {
        var state = DeviceFrameState(profileID: "iphone-16")
        let first = DeviceEmulation(state: state, scale: 0.66)

        state.landscape = true
        let turned = DeviceEmulation(state: state, scale: 0.66)
        let (turnCalls, turnReload) = turned.calls(from: first)
        #expect(turnCalls.map(\.0) == ["Emulation.setDeviceMetricsOverride"])
        #expect(!turnReload)
        let orientation = turnCalls[0].1["screenOrientation"] as? [String: Any]
        #expect(orientation?["type"] as? String == "landscapePrimary")

        state.scheme = .dark
        let dark = DeviceEmulation(state: state, scale: 0.66)
        let (darkCalls, _) = dark.calls(from: turned)
        #expect(darkCalls.map(\.0) == ["Emulation.setEmulatedMedia"])
        let features = darkCalls[0].1["features"] as? [[String: String]]
        #expect(features == [["name": "prefers-color-scheme", "value": "dark"]])

        #expect(dark.calls(from: dark).calls.isEmpty)

        // Another platform: the page must start again to see it.
        state.profileID = "pixel-8"
        #expect(DeviceEmulation(state: state, scale: 0.66).calls(from: dark).reload)
    }

    @Test func clearingTakesEveryOverrideAwayWithTheSizeLast() {
        let phone = DeviceEmulation(state: DeviceFrameState(profileID: "iphone-16"), scale: 1)
        let (calls, reload) = DeviceEmulation.clearing(phone)
        #expect(calls.last?.0 == "Emulation.clearDeviceMetricsOverride")
        #expect(calls.contains { $0.0 == "Emulation.setUserAgentOverride" && $0.1["userAgent"] as? String == "" })
        #expect(calls.contains { $0.0 == "Emulation.setTouchEmulationEnabled" && $0.1["enabled"] as? Bool == false })
        #expect(reload)
        #expect(!DeviceEmulation.clearing(DeviceEmulation(state: DeviceFrameState(profileID: "laptop"), scale: 1)).reload)
    }
}
