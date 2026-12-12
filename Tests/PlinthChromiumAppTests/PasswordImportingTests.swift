import Foundation
import Testing
import PlinthBrowserImport
import PlinthModel
import PlinthPasswords
@testable import PlinthChromiumApp

@MainActor @Suite struct PasswordImportingTests {
    private func login(_ url: String, _ user: String, profile: String = "Default") -> ImportedLogin {
        ImportedLogin(url: URL(string: url)!, username: user, password: "made-up", profile: profile)
    }

    @Test func savesEachProfileToItsOwnVaultAndNothingTwice() throws {
        let student = ProfileID(UUID())
        let main = InMemoryVault(), other = InMemoryVault()
        let logins = [login("https://a.example/", "me"), login("https://a.example/", "me", profile: "Profile 1"),
                      login("https://b.example/", "me", profile: "Profile 1"), login("ftp://c.example/", "me")]
        func save() -> PasswordImportResult {
            PasswordImporting.save(logins, profile: { $0.profile == "Default" ? nil : student },
                                   vault: { $0 == nil ? main : other })
        }
        #expect(save() == PasswordImportResult(added: 3, skipped: 1))
        #expect(try main.list().count == 1)
        #expect(try other.list().count == 2)
        #expect(save() == PasswordImportResult(duplicates: 3, skipped: 1))
        #expect(try main.list().count == 1)
        #expect(try other.list().count == 2)
    }

    @Test func aVaultThatRefusesIsCounted() {
        let vault = InMemoryVault()
        vault.failure = .keychain(status: -1)
        let result = PasswordImporting.save([login("https://a.example/", "me")], profile: { _ in nil }, vault: { _ in vault })
        #expect(result == PasswordImportResult(failed: 1))
    }

    @Test func theSummarySaysWhatWasAddedAndWhatWasThere() {
        var outcome = ArcImportOutcome()
        outcome.sidebar.pins = 2
        outcome.passwords = PasswordImportResult(added: 5, duplicates: 1)
        #expect(ArcImportCopy.summary(outcome) == "Imported 2 pins and 5 passwords. 1 password was already there.")
        outcome = ArcImportOutcome()
        outcome.passwords = PasswordImportResult(duplicates: 3)
        #expect(ArcImportCopy.summary(outcome) == "Nothing new to import: Lintel already has it. 3 passwords were already there.")
        outcome = ArcImportOutcome()
        outcome.passwordFailure = "Passwords weren't imported."
        #expect(ArcImportCopy.summary(outcome).isEmpty)
    }

    @Test func savedPasswordsAreOnUnlessTurnedOff() {
        #expect(ArcImportChoices().passwords)
        #expect(!ArcImportChoices(pins: false, openTabs: false, history: false, bookmarks: false).isEmpty)
    }
}
