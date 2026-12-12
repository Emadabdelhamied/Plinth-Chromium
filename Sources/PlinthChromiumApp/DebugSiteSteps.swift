import Foundation
import PlinthCEF

/// Scripted steps for Site Settings and Clear browsing data (see DebugSteps.swift). Scratch profiles only.
@MainActor
extension DebugSteps {
    /// Runs one step, or returns false if it isn't one of these.
    static func runSites(_ command: String, _ arg: String, _ app: ChromiumApp) async -> Bool {
        let words = arg.split(separator: " ").map(String.init)
        switch command {
        case "siteset":
            // siteset <permission> default|<site> allow|block|ask|remove
            guard app.isScratchProfile, words.count == 3, let permission = SitePermission(rawValue: words[0]) else {
                log("siteset: <permission> default|<site> allow|block|ask|remove"); return true
            }
            let site = words[1] == "default" ? nil : SiteSettingsRules.origin(from: words[1])
            if words[2] == "remove", let site {
                app.siteSettings.removeException(for: permission, site: site)
            } else if let decision = SiteDecision(rawValue: words[2]) {
                if let site { app.siteSettings.setException(decision, for: permission, site: site) }
                else if words[1] == "default" { app.siteSettings.setDefault(decision, for: permission) }
            } else {
                log("siteset: unknown answer"); return true
            }
            try? await Task.sleep(for: .milliseconds(300))
        case "sitestate":
            // sitestate [permission]: what every profile holds, as Settings lists it.
            app.siteSettings.load()
            try? await Task.sleep(for: .seconds(1))
            for permission in SitePermission.allCases where words.isEmpty || words[0] == permission.rawValue {
                let list = app.siteSettings.exceptions(for: permission)
                    .map { "\($0.label)=\($0.decision.rawValue)\($0.differs ? " (differs)" : "")\($0.site == nil ? " (pattern)" : "")" }
                log("sitestate: \(permission.rawValue) default=\(app.siteSettings.currentDefault(for: permission).rawValue) sites=\(list)")
            }
        case "cleardata":
            // cleardata [history] [cookies] [cache] [lastHour|lastDay|lastWeek|allTime]: without asking.
            guard app.isScratchProfile else { log("cleardata: needs a scratch profile"); return true }
            let data = BrowsingData(history: words.contains("history"), cookies: words.contains("cookies"),
                                    cache: words.contains("cache"),
                                    range: words.compactMap(BrowsingData.Range.init(rawValue:)).first ?? .allTime)
            let report = await app.clearBrowsingData(data)
            log("cleardata: history=\(report.historyRemoved) profiles=\(report.profiles) failed=\(report.failed)")
        default:
            return false
        }
        return true
    }
}
