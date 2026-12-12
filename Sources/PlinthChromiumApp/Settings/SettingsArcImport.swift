import SwiftUI
import PlinthBrowserImport

/// Settings ▸ Import for Arc: what Arc has, in numbers, and which of it to bring over.
struct ArcImportCard: View {
    let app: ChromiumApp
    @Environment(\.settingsTheme) private var t
    @State private var data: ArcImport?
    @State private var choices = ArcImportChoices()
    @State private var running = false
    @State private var outcome: ArcImportOutcome?
    @State private var failure: ImportFailure?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsCard(heading: "From Arc") {
                if let data {
                    contents(data)
                } else if let failure {
                    ImportProblemRows(source: .arc, failure: failure)
                    HStack {
                        SettingsButton(title: "Try Again") { scan() }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14).padding(.bottom, 10)
                } else {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Looking through Arc's data…").font(.system(size: 12)).foregroundStyle(t.p.secondary)
                    }
                    .padding(14)
                }
            }
            if let data, !data.extensions.isEmpty { extensions(data.extensions) }
        }
        .onAppear { if data == nil { scan() } }
    }

    @ViewBuilder private func contents(_ data: ArcImport) -> some View {
        SettingsRow(title: "Arc", caption: found(data)) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 17)).foregroundStyle(t.accentText)
                .accessibilityLabel("Found on this Mac")
        }
        if let failure = data.sidebarFailure {
            SettingsDivider()
            ImportProblemRows(source: .arc, failure: failure)
        }
        let pinned = data.sidebar.favouriteTabs.count + data.sidebar.pinnedTabs.count
        let open = data.sidebar.unpinnedTabs.count
        option("Favourites and pinned tabs", ArcImportCopy.pinsSummary(data.sidebar) + (pinned > 0 ? " They become pins, in a space for each Arc space." : ""),
               \.pins, count: pinned)
        option("Open tabs", open == 0 ? "Arc has none below the divider."
               : ArcImportCopy.counted(open, "tab") + " from below the divider. They load when you select them.",
               \.openTabs, count: open)
        option("History", ArcImportCopy.counted(data.visitCount, "visit") + archivedNote(data), \.history,
               count: data.visitCount + data.archived.count)
        option("Bookmarks", data.bookmarkCount == 0 ? "Arc has none besides its sidebar."
               : ArcImportCopy.counted(data.bookmarkCount, "bookmark") + ".", \.bookmarks, count: data.bookmarkCount)
        if let engine = data.searchEngine, engine.engine != app.settings.value.searchEngine {
            option("Search engine", "Search with \(engine.name), as Arc does.", \.searchEngine, count: 1)
        }
        if data.cookieCount > 0 {
            option("Stay signed in", ArcImportCopy.counted(data.cookieCount, "cookie")
                   + " from Arc. Sites you're already signed in to are left alone, and Google accounts aren't brought over: you sign in to them again. macOS asks for your Keychain password. Quit Arc first.", \.signIns, count: data.cookieCount)
        }
        if data.loginCount > 0 {
            option("Saved passwords", ArcImportCopy.counted(data.loginCount, "password")
                   + " from Arc. macOS asks for Keychain access: choose Allow.", \.passwords, count: data.loginCount)
        }
        SettingsDivider()
        HStack(spacing: 12) {
            SettingsButton(title: running ? "Importing…" : "Import…", style: .accent) { start(data) }
                .disabled(running || selected(data).isEmpty)
            if running { ProgressView().controlSize(.small) }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        if let outcome {
            SettingsDivider()
            let summary = ArcImportCopy.summary(outcome)
            if !summary.isEmpty { SettingsNote(text: summary, tone: .good) }
            if let problem = outcome.passwordFailure { SettingsNote(text: problem, tone: .error) }
            ForEach(outcome.notes, id: \.self) { SettingsNote(text: $0) }
        }
        if let failure {
            SettingsDivider()
            ImportProblemRows(source: .arc, failure: failure)
        }
    }

    @ViewBuilder private func option(_ title: String, _ caption: String, _ key: WritableKeyPath<ArcImportChoices, Bool>,
                                     count: Int) -> some View {
        SettingsDivider()
        SettingsRow(title: title, caption: caption) {
            Toggle("Import \(title.lowercased())", isOn: Binding(get: { count > 0 && choices[keyPath: key] },
                                                                 set: { choices[keyPath: key] = $0 }))
                .labelsHidden().toggleStyle(.checkbox).disabled(count == 0)
        }
    }

    private func extensions(_ list: [ArcExtension]) -> some View {
        SettingsCard(heading: "Extensions in Arc") {
            SettingsNote(text: "Extensions can't be copied over. Add the ones you want from the Chrome Web Store.")
            ForEach(list) { ext in
                SettingsDivider()
                SettingsRow(title: ext.name, caption: ext.isEnabled ? nil : "Turned off in Arc") {
                    if app.keyController(excludingPrivate: true).flatMap({ app.extensions.profile(for: $0.windowID)?.item(ext.id) }) != nil {
                        Text("Added").font(.system(size: 11.5)).foregroundStyle(t.p.secondary)
                    } else {
                        SettingsButton(title: "Open Web Store") {
                            app.openInNewPage(ext.storeURL)
                            app.keyController?.window.makeKeyAndOrderFront(nil)
                        }
                            .accessibilityLabel("Open \(ext.name) in the Chrome Web Store")
                    }
                }
            }
        }
    }

    private func found(_ data: ArcImport) -> String {
        var text = "Found on this Mac"
        if !data.spaces.isEmpty {
            text += ", with \(ArcImportCopy.counted(data.spaces.count, "space")): \(data.spaces.map(\.name).joined(separator: ", "))"
        }
        if data.profiles.count > 1 { text += ". All \(data.profiles.count) profiles are imported" }
        return text + "."
    }

    private func archivedNote(_ data: ArcImport) -> String {
        data.archived.isEmpty ? "." : ", plus archived tabs Arc's history no longer lists."
    }

    /// The choices that have something behind them.
    private func selected(_ data: ArcImport) -> ArcImportChoices {
        var c = choices
        c.pins = c.pins && !(data.sidebar.favouriteTabs.isEmpty && data.sidebar.pinnedTabs.isEmpty)
        c.openTabs = c.openTabs && !data.sidebar.unpinnedTabs.isEmpty
        c.history = c.history && data.visitCount + data.archived.count > 0
        c.bookmarks = c.bookmarks && data.bookmarkCount > 0
        c.searchEngine = c.searchEngine && data.searchEngine.map { $0.engine != app.settings.value.searchEngine } == true
        c.signIns = c.signIns && data.cookieCount > 0
        c.passwords = c.passwords && data.loginCount > 0
        return c
    }

    private func scan() {
        failure = nil
        let home = app.importHome
        Task { @MainActor in
            let result = await Task.detached { () -> Result<ArcImport, ImportFailure> in
                do throws(ImportFailure) { return .success(try ArcImport.read(home: home)) }
                catch { return .failure(error) }
            }.value
            switch result {
            case .success(let found): data = found
            case .failure(let error): failure = error
            }
        }
    }

    private func start(_ shown: ArcImport) {
        running = true; outcome = nil; failure = nil
        let choices = selected(shown), home = app.importHome
        Task { @MainActor in
            // Read again: Arc may have changed since the screen was opened.
            let fresh = await Task.detached { try? ArcImport.read(home: home) }.value ?? shown
            do throws(ImportFailure) { outcome = try await app.importArc(fresh, choices) }
            catch { failure = error }
            data = fresh
            running = false
        }
    }
}
