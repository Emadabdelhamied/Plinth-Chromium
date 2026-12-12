import Testing
import Foundation
@testable import PlinthBrowserImport

@Suite struct CookiePlanTests {
    private func cookie(_ host: String, _ name: String = "a", path: String = "/") -> ImportedCookie {
        ImportedCookie(host: host, name: name, value: "v", path: path, isSecure: true, isHTTPOnly: false,
                       expires: nil, sameSite: 0, priority: 1, profile: "Default")
    }

    @Test func googleAccountHosts() {
        for host in [".google.com", "accounts.google.com", ".google.co.uk", "mail.google.com.au", ".google.de",
                     ".youtube.com", "www.youtube.com", ".googleusercontent.com", "lh3.googleusercontent.com",
                     "gmail.com", ".mail.gmail.com", "GOOGLE.com"] {
            #expect(CookiePlan.isGoogleAccountHost(host), "\(host)")
        }
    }

    @Test func otherHostsAreNotGoogle() {
        for host in [".example.com", "notgoogle.com", "google.evil.com", "google.com.evil.com", "evilyoutube.com",
                     "gmail.com.example.org", ".github.com", "googleapis.com"] {
            #expect(!CookiePlan.isGoogleAccountHost(host), "\(host)")
        }
    }

    @Test func existingCookiesAreLeftAlone() {
        let existing: Set<CookiePlan.Key> = [.init(host: "example.com", name: "sid", path: "/")]
        let plan = CookiePlan.make([cookie(".example.com", "sid"), cookie("example.com", "sid"), cookie(".example.com", "other"),
                                    cookie(".example.com", "sid", path: "/app")], existing: existing)
        #expect(plan.toStore.map(\.name) == ["other", "sid"])
        #expect(plan.toStore.last?.path == "/app")
        #expect(plan.leftAlone == 2)
        #expect(plan.google == 0)
    }

    @Test func googleCookiesAreDroppedAndCounted() {
        let plan = CookiePlan.make([cookie(".google.com", "SID"), cookie(".youtube.com"), cookie(".example.com")], existing: [])
        #expect(plan.toStore.map(\.host) == [".example.com"])
        #expect(plan.google == 2)
        #expect(plan.leftAlone == 0)
    }

    @Test func googleIsNotCountedAsLeftAlone() {
        let existing: Set<CookiePlan.Key> = [.init(host: "google.com", name: "SID", path: "/")]
        let plan = CookiePlan.make([cookie(".google.com", "SID")], existing: existing)
        #expect(plan.google == 1)
        #expect(plan.leftAlone == 0)
        #expect(plan.toStore.isEmpty)
    }
}
