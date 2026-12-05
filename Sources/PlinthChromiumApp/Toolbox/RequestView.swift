import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// The Request tool: history on the left, the request above, its answer below.
struct RequestView: View {
    @Bindable var toolbox: ToolboxController
    @State private var tab: RequestTab = .params
    @State private var importing = false
    @State private var saving = false
    @State private var saveName = ""
    @Environment(\.settingsTheme) private var t

    enum RequestTab: String, CaseIterable { case params = "Params", headers = "Headers", body = "Body", auth = "Auth",
                                            variables = "Variables", options = "Options", code = "Code" }

    var body: some View {
        VStack(spacing: 0) {
            ToolHeader(title: "Request", subtitle: "Send a request to an API and read its answer, like a small Postman.") {
                SettingsButton(title: "New", systemImage: "plus") { toolbox.newRequest() }
                SettingsButton(title: "Import cURL…", systemImage: "terminal") { importing = true }
                SettingsButton(title: "Save…", systemImage: "bookmark") {
                    saveName = toolbox.draft.name.isEmpty ? toolbox.draft.summary : toolbox.draft.name
                    saving = true
                }
            }
            HStack(spacing: 12) {
                RequestList(toolbox: toolbox).frame(width: 232)
                VStack(spacing: 10) {
                    AddressBar(toolbox: toolbox)
                    VSplitView {
                        editor.frame(minHeight: 160).padding(.bottom, 6)
                        ResponsePane(toolbox: toolbox).frame(minHeight: 190).padding(.top, 6)
                    }
                }
                .frame(minWidth: 520)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
        .sheet(isPresented: $importing) { CurlImportSheet(toolbox: toolbox) }
        .sheet(isPresented: $saving) { saveSheet }
    }

    private func count(_ fields: [RequestDraft.Field]) -> Int { fields.filter { $0.enabled && !$0.isBlank }.count }

    private var editor: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                ForEach(RequestTab.allCases, id: \.self) { item in
                    let badge: Int = switch item {
                    case .params: count(toolbox.draft.params)
                    case .headers: count(toolbox.draft.headers)
                    case .variables: count(toolbox.variables)
                    default: 0
                    }
                    TabButton(title: item.rawValue, badge: badge,
                              dot: (item == .body && toolbox.draft.body.kind != .none) || (item == .auth && toolbox.draft.auth.kind != .none),
                              selected: tab == item) { tab = item }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).frame(height: 36)
            Rectangle().fill(t.p.divider).frame(height: 0.5)
            Group {
                switch tab {
                case .params:
                    FieldTable(fields: $toolbox.draft.params, note: "Added to the URL's query. {{variables}} work here.")
                case .headers:
                    FieldTable(fields: $toolbox.draft.headers, namePlaceholder: "Header", suggestions: Self.headerNames,
                               note: "Lintel adds Content-Type for the body, Accept: */* and the Auth header unless you set them here.")
                case .body: BodyEditor(toolbox: toolbox)
                case .auth: AuthEditor(toolbox: toolbox)
                case .variables:
                    FieldTable(fields: $toolbox.variables, namePlaceholder: "Variable", secrets: true,
                               note: "Write {{name}} anywhere in the request. Also {{$timestamp}}, {{$isoTimestamp}}, {{$uuid}} and "
                                   + "{{$randomInt}}. A locked variable's value is kept only until Lintel quits.")
                case .options: OptionsEditor(toolbox: toolbox)
                case .code: CodeEditor(toolbox: toolbox)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(t.p.surface.opacity(t.isDark ? 0.55 : 0.85)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(t.p.border, lineWidth: 0.5))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    static let headerNames = ["Accept", "Accept-Language", "Authorization", "Cache-Control", "Content-Type", "Cookie", "If-None-Match",
                              "Origin", "Referer", "User-Agent", "X-API-Key", "X-Requested-With"]

    private var saveSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Save Request").font(Brand.display(17))
            Text("Saved requests are listed under Saved. Tokens, passwords and keys aren't saved with them.")
                .font(.system(size: 12)).foregroundStyle(t.p.secondary).fixedSize(horizontal: false, vertical: true)
            OptionTextField(title: "Name", placeholder: "e.g. Sign in", text: $saveName)
            HStack {
                Spacer()
                SettingsButton(title: "Cancel") { saving = false }
                SettingsButton(title: "Save", style: .accent) {
                    let name = saveName.trimmingCharacters(in: .whitespaces)
                    if !name.isEmpty { toolbox.saveRequest(named: name) }
                    saving = false
                }
                .keyboardShortcut(.defaultAction)
                .disabled(saveName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}

// MARK: - Method colours

enum MethodStyle {
    static func colour(_ method: String, dark: Bool) -> Color {
        switch method.uppercased() {
        case "GET": dark ? Color(red: 0.50, green: 0.85, blue: 0.60) : Color(red: 0.13, green: 0.52, blue: 0.27)
        case "POST": dark ? Color(red: 1.0, green: 0.76, blue: 0.45) : Color(red: 0.72, green: 0.42, blue: 0.0)
        case "PUT": dark ? Color(red: 0.58, green: 0.67, blue: 1.0) : Color(red: 0.18, green: 0.36, blue: 0.92)
        case "PATCH": dark ? Color(red: 0.83, green: 0.65, blue: 1.0) : Color(red: 0.52, green: 0.25, blue: 0.75)
        case "DELETE": dark ? Color(red: 1.0, green: 0.50, blue: 0.50) : Color(red: 0.78, green: 0.18, blue: 0.18)
        default: dark ? Color(white: 0.7) : Color(white: 0.4)
        }
    }

    static func status(_ code: Int?, dark: Bool) -> Color {
        guard let code else { return dark ? Color(red: 1.0, green: 0.5, blue: 0.5) : Color(red: 0.78, green: 0.18, blue: 0.18) }
        switch code {
        case 200..<300: return colour("GET", dark: dark)
        case 300..<400: return colour("PUT", dark: dark)
        case 400..<500: return colour("POST", dark: dark)
        default: return colour("DELETE", dark: dark)
        }
    }
}

// MARK: - The address bar

private struct AddressBar: View {
    @Bindable var toolbox: ToolboxController
    @Environment(\.settingsTheme) private var t

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Menu {
                    ForEach(RequestDraft.methods, id: \.self) { method in
                        Button(method) { toolbox.draft.method = method }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(toolbox.draft.method).font(.system(size: 12.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(MethodStyle.colour(toolbox.draft.method, dark: t.isDark))
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(t.p.tertiary)
                    }
                    .padding(.horizontal, 10).frame(height: 30)
                    .contentShape(Rectangle())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Method")
                Rectangle().fill(t.p.divider).frame(width: 0.5, height: 20)
                TextField("https://api.example.com/users  ·  {{baseUrl}}/users", text: $toolbox.draft.url)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13, design: .monospaced))
                    .autocorrectionDisabled()
                    .onSubmit { toolbox.send() }
                    .accessibilityLabel("URL")
                if toolbox.sending {
                    SettingsButton(title: "Stop", systemImage: "stop.fill", style: .destructive) { toolbox.stopSending() }
                        .keyboardShortcut(".", modifiers: .command)
                } else {
                    SettingsButton(title: "Send", systemImage: "paperplane.fill", style: .accent) { toolbox.send() }
                        .keyboardShortcut(.return, modifiers: .command)
                        .help("Send (⌘↩)")
                }
            }
            .padding(.leading, 4).padding(.trailing, 4).frame(height: 40)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(t.p.inputFill))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(t.p.border, lineWidth: 0.5))
            if !missing.isEmpty {
                Label("No value for " + missing.map { "{{\($0)}}" }.joined(separator: ", ") + ". Add it under Variables.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5)).foregroundStyle(t.amber).padding(.leading, 6)
            }
        }
    }

    private var missing: [String] {
        let d = toolbox.draft
        var texts = [d.url, d.body.text, d.auth.token, d.auth.username, d.auth.password, d.auth.keyValue]
        texts += (d.params + d.headers + d.body.fields).filter(\.enabled).flatMap { [$0.name, $0.value] }
        let variables = RequestVariables(toolbox.variables)
        var seen: [String] = []
        for name in texts.flatMap(variables.missing(in:)) where !seen.contains(name) { seen.append(name) }
        return seen
    }
}

private struct TabButton: View {
    var title: String
    var badge = 0
    var dot = false
    var selected: Bool
    var action: () -> Void
    @Environment(\.settingsTheme) private var t
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title).font(.system(size: 12, weight: selected ? .semibold : .medium))
                if badge > 0 {
                    Text("\(badge)").font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .padding(.horizontal, 5).frame(height: 15)
                        .background(Capsule().fill(selected ? t.accent.opacity(0.18) : t.p.fill))
                }
                if dot { Circle().fill(t.accent).frame(width: 5, height: 5) }
            }
            .foregroundStyle(selected ? t.accentText : t.p.secondary)
            .padding(.horizontal, 9).frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(selected ? t.accent.opacity(0.12) : hovered ? t.p.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

// MARK: - Rows of names and values

struct FieldTable: View {
    @Binding var fields: [RequestDraft.Field]
    var namePlaceholder = "Name"
    var valuePlaceholder = "Value"
    var files = false
    var secrets = false
    var suggestions: [String] = []
    var note: String? = nil
    @Environment(\.settingsTheme) private var t

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 5) {
                ForEach($fields) { $field in
                    row($field)
                }
                HStack(spacing: 8) {
                    Button { fields.append(.init()) } label: {
                        Label("Add", systemImage: "plus").font(.system(size: 12, weight: .medium)).foregroundStyle(t.accentText)
                    }
                    .buttonStyle(.plain)
                    if !fields.isEmpty {
                        Button { fields.removeAll() } label: {
                            Text("Remove All").font(.system(size: 12)).foregroundStyle(t.p.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.leading, 30).padding(.top, 2)
                if let note {
                    Text(note).font(.system(size: 11)).foregroundStyle(t.p.tertiary).fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 6).padding(.leading, 4)
                }
            }
            .padding(12)
        }
    }

    private func row(_ field: Binding<RequestDraft.Field>) -> some View {
        let f = field.wrappedValue
        return HStack(spacing: 6) {
            Toggle("", isOn: field.enabled).toggleStyle(.checkbox).labelsHidden().help(f.enabled ? "Used" : "Not used")
            cell(namePlaceholder, field.name, mono: true)
                .frame(width: 170)
                .overlay(alignment: .trailing) {
                    if !suggestions.isEmpty {
                        Menu {
                            ForEach(suggestions, id: \.self) { name in Button(name) { field.wrappedValue.name = name } }
                        } label: {
                            Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(t.p.tertiary)
                                .frame(width: 18, height: 22).contentShape(Rectangle())
                        }
                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                    }
                }
            if let path = f.file {
                HStack(spacing: 6) {
                    Image(systemName: "doc").font(.system(size: 11))
                    Text((path as NSString).lastPathComponent).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(t.p.primary)
                .padding(.horizontal, 8).frame(maxWidth: .infinity).frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(t.p.fill))
                .help(path)
            } else if secrets && f.secret {
                SecureField(valuePlaceholder, text: field.value)
                    .textFieldStyle(.plain).font(.system(size: 12, design: .monospaced))
                    .padding(.horizontal, 8).frame(height: 26)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(t.p.inputFill))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(t.p.border, lineWidth: 0.5))
            } else {
                cell(valuePlaceholder, field.value, mono: true)
            }
            if files {
                Menu {
                    Button("Text") { field.wrappedValue.file = nil }
                    Button("File…") { if let path = chooseFile() { field.wrappedValue.file = path } }
                } label: {
                    Image(systemName: f.file == nil ? "textformat" : "doc").font(.system(size: 11)).foregroundStyle(t.p.secondary)
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help("Text or a file")
            }
            if secrets {
                ToolIconButton(symbol: f.secret ? "lock.fill" : "lock.open", help: f.secret ? "Kept until Lintel quits" : "Saved") {
                    field.wrappedValue.secret.toggle()
                }
            }
            ToolIconButton(symbol: "minus.circle", help: "Remove") { fields.removeAll { $0.id == f.id } }
        }
        .opacity(f.enabled ? 1 : 0.55)
    }

    private func cell(_ placeholder: String, _ text: Binding<String>, mono: Bool) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.plain)
            .font(.system(size: 12, design: mono ? .monospaced : .default))
            .autocorrectionDisabled()
            .padding(.horizontal, 8).frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(t.p.inputFill))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(t.p.border, lineWidth: 0.5))
    }
}

@MainActor
private func chooseFile() -> String? {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = false
    panel.canChooseDirectories = false
    return panel.runModal() == .OK ? panel.url?.path : nil
}

// MARK: - Body, auth, options, code

private struct BodyEditor: View {
    @Bindable var toolbox: ToolboxController
    @Environment(\.settingsTheme) private var t

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                SettingsSegmented(label: "Body", options: [(RequestDraft.BodyKind.none, "None"), (.json, "JSON"), (.text, "Text"), (.xml, "XML"),
                                                          (.form, "Form"), (.multipart, "Multipart"), (.binary, "File")],
                                  selection: $toolbox.draft.body.kind)
                Spacer(minLength: 0)
                if toolbox.draft.body.kind == .json {
                    ToolIconButton(symbol: "text.alignleft", help: "Format the JSON") {
                        if let json = try? OrderedJSON.parse(toolbox.draft.body.text) { toolbox.draft.body.text = json.text(indent: 2) }
                    }
                }
            }
            .padding(10)
            if ["GET", "HEAD"].contains(toolbox.draft.method), toolbox.draft.body.kind != .none {
                ToolStatus(text: "\(toolbox.draft.method) requests go without a body. Pick POST, PUT or PATCH to send it.", symbol: "info.circle")
            }
            switch toolbox.draft.body.kind {
            case .none:
                Text(["GET", "HEAD"].contains(toolbox.draft.method) ? "This request has no body." : "No body. Pick a kind above to add one.")
                    .font(.system(size: 12)).foregroundStyle(t.p.tertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .json, .text, .xml:
                CodeTextView(text: $toolbox.draft.body.text, language: toolbox.draft.body.kind == .json ? .json : toolbox.draft.body.kind == .xml ? .xml : .plain,
                             placeholder: toolbox.draft.body.kind == .json ? "{ \"name\": \"Lintel\" }" : "")
                if toolbox.draft.body.kind == .json, !toolbox.draft.body.text.isEmpty, !toolbox.draft.body.text.contains("{{") {
                    if case .failure(let error) = Result(catching: { try OrderedJSON.parse(toolbox.draft.body.text) }) {
                        ToolStatus(text: (error as? JSONParseError)?.description ?? "Not valid JSON", tone: .error, symbol: "exclamationmark.triangle.fill")
                    }
                }
            case .form:
                FieldTable(fields: $toolbox.draft.body.fields, note: "Sent as application/x-www-form-urlencoded.")
            case .multipart:
                FieldTable(fields: $toolbox.draft.body.fields, files: true, note: "Sent as multipart/form-data. A row can hold a file.")
            case .binary:
                HStack(spacing: 10) {
                    Image(systemName: "doc").foregroundStyle(t.p.secondary)
                    Text(toolbox.draft.body.file.map { ($0 as NSString).lastPathComponent } ?? "No file chosen")
                        .font(.system(size: 12.5)).foregroundStyle(toolbox.draft.body.file == nil ? t.p.tertiary : t.p.primary)
                        .lineLimit(1).truncationMode(.middle)
                    SettingsButton(title: "Choose File…") { if let path = chooseFile() { toolbox.draft.body.file = path } }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .frame(maxHeight: .infinity, alignment: .top)
            }
        }
    }
}

private struct AuthEditor: View {
    @Bindable var toolbox: ToolboxController
    @State private var reveal = false
    @Environment(\.settingsTheme) private var t

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                SettingsSegmented(label: "Auth", options: RequestDraft.AuthKind.allCases.map { ($0, $0.title) }, selection: $toolbox.draft.auth.kind)
                switch toolbox.draft.auth.kind {
                case .none:
                    Text("No Authorization header is added.").font(.system(size: 12)).foregroundStyle(t.p.tertiary)
                case .bearer:
                    secret("Token", text: $toolbox.draft.auth.token, placeholder: "eyJhbGciOi… or {{token}}")
                    Text("Sent as Authorization: Bearer <token>.").font(.system(size: 11)).foregroundStyle(t.p.tertiary)
                case .basic:
                    OptionTextField(title: "User name", placeholder: "", text: $toolbox.draft.auth.username).frame(maxWidth: 340)
                    secret("Password", text: $toolbox.draft.auth.password, placeholder: "")
                case .apiKey:
                    OptionTextField(title: "Name", placeholder: "X-API-Key", text: $toolbox.draft.auth.keyName).frame(maxWidth: 340)
                    secret("Value", text: $toolbox.draft.auth.keyValue, placeholder: "or {{apiKey}}")
                    Picker("Send it in", selection: $toolbox.draft.auth.inQuery) {
                        Text("A header").tag(false)
                        Text("The query").tag(true)
                    }
                    .pickerStyle(.radioGroup).font(.system(size: 12))
                }
                if toolbox.draft.auth.kind != .none {
                    Text("Tokens, passwords and keys are kept only until Lintel quits. For one you use often, add a locked variable.")
                        .font(.system(size: 11)).foregroundStyle(t.p.tertiary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func secret(_ title: String, text: Binding<String>, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(t.p.secondary)
            HStack(spacing: 6) {
                Group {
                    if reveal { TextField(placeholder, text: text) } else { SecureField(placeholder, text: text) }
                }
                .textFieldStyle(.plain).font(.system(size: 12.5, design: .monospaced)).autocorrectionDisabled()
                ToolIconButton(symbol: reveal ? "eye.slash" : "eye", help: reveal ? "Hide" : "Show") { reveal.toggle() }
            }
            .padding(.leading, 10).padding(.trailing, 2).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(t.p.inputFill))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(t.p.border, lineWidth: 0.5))
            .frame(maxWidth: 460)
        }
    }
}

private struct OptionsEditor: View {
    @Bindable var toolbox: ToolboxController
    @State private var cookies = 0
    @Environment(\.settingsTheme) private var t

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Text("Give up after").font(.system(size: 12.5))
                    SettingsStepper(label: "Timeout", valueText: "\(Int(toolbox.draft.timeout)) s", isDefault: toolbox.draft.timeout == 30,
                                    canDecrement: toolbox.draft.timeout > 5, canIncrement: toolbox.draft.timeout < 600,
                                    decrement: { toolbox.draft.timeout = max(5, toolbox.draft.timeout - 5) },
                                    increment: { toolbox.draft.timeout = min(600, toolbox.draft.timeout + 5) },
                                    reset: { toolbox.draft.timeout = 30 })
                }
                OptionToggle(title: "Follow redirects", help: "Off: see the 301 or 302 itself", isOn: $toolbox.draft.followRedirects)
                OptionToggle(title: "Trust self-signed certificates",
                             help: "Only for servers on this Mac or your local network, such as a dev server with its own certificate",
                             isOn: $toolbox.draft.trustLocalCertificates)
                HStack(spacing: 10) {
                    Text(cookies == 1 ? "1 cookie kept from earlier answers" : "\(cookies) cookies kept from earlier answers")
                        .font(.system(size: 12.5)).foregroundStyle(t.p.secondary)
                    SettingsButton(title: "Clear Cookies") { toolbox.runner.clearCookies(); cookies = toolbox.runner.cookieCount }
                        .disabled(cookies == 0)
                }
                Text("The Request tool has its own cookies, separate from your pages, and forgets them when Lintel quits.")
                    .font(.system(size: 11)).foregroundStyle(t.p.tertiary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { cookies = toolbox.runner.cookieCount }
    }
}

private struct CodeEditor: View {
    @Bindable var toolbox: ToolboxController
    @State private var kind = "curl"

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                SettingsSegmented(label: "Code", options: [("curl", "cURL"), ("http", "Dart · http"), ("dio", "Dart · Dio")], selection: $kind)
                Spacer(minLength: 0)
                ToolIconButton(symbol: "doc.on.doc", help: "Copy") { ToolboxFiles.copy(code) }
            }
            .padding(10)
            CodeTextView(text: .constant(code), language: kind == "curl" ? .plain : .dart, editable: false)
        }
        .onAppear { kind = toolbox.preferences.dartClient == "dio" ? "dio" : kind }
    }

    private var code: String {
        do {
            let prepared = try toolbox.prepared()
            switch kind {
            case "http": return RequestCode.dart(prepared, draft: toolbox.draft, client: .http)
            case "dio": return RequestCode.dart(prepared, draft: toolbox.draft, client: .dio)
            default: return RequestCode.curl(prepared, draft: toolbox.draft)
            }
        } catch {
            return "// " + error.localizedDescription
        }
    }
}

// MARK: - The answer

private struct ResponsePane: View {
    @Bindable var toolbox: ToolboxController
    @State private var tab = "Body"
    @State private var pretty = true
    @Environment(\.settingsTheme) private var t

    var body: some View {
        VStack(spacing: 0) {
            // Two rows, so the status, the numbers and the tabs never squeeze each other in a narrow pane.
            HStack(spacing: 10) {
                if let r = toolbox.response {
                    Text("\(r.status) \(r.statusText)")
                        .font(.system(size: 12, weight: .bold).monospacedDigit())
                        .foregroundStyle(MethodStyle.status(r.status, dark: t.isDark))
                        .lineLimit(1).fixedSize()
                        .padding(.horizontal, 8).frame(height: 22)
                        .background(Capsule().fill(MethodStyle.status(r.status, dark: t.isDark).opacity(0.14)))
                    metric(duration(r.duration), "clock")
                    metric(ByteCountFormatter.string(fromByteCount: Int64(r.body.count), countStyle: .file), "arrow.down.circle")
                    if !r.redirects.isEmpty { metric(r.redirects.count == 1 ? "1 redirect" : "\(r.redirects.count) redirects", "arrow.turn.down.right") }
                } else {
                    Text("ANSWER").font(Brand.display(10.5, weight: .bold)).tracking(0.7).foregroundStyle(t.p.tertiary)
                }
                Spacer(minLength: 0)
                if let r = toolbox.response, tab == "Body", !r.isImage {
                    if toolbox.responsePretty != nil {
                        SettingsSegmented(label: "Layout", options: [(true, "Pretty"), (false, "Raw")], selection: $pretty)
                            .fixedSize()
                    }
                    if r.isJSON {
                        SettingsButton(title: "To Dart", systemImage: "curlybraces") {
                            toolbox.convertToDart(toolbox.responseText, suggestedName: r.url?.lastPathComponent)
                        }
                        .fixedSize()
                        .help("Make Dart classes from this JSON")
                    }
                    ToolIconButton(symbol: "doc.on.doc", help: "Copy the body") { ToolboxFiles.copy(shownText) }
                }
                if toolbox.response != nil {
                    ToolIconButton(symbol: "square.and.arrow.down", help: "Save the body…") { save() }
                }
            }
            .padding(.horizontal, 10).frame(height: 40)
            if let r = toolbox.response {
                HStack(spacing: 4) {
                    ForEach(["Body", "Headers", "Cookies", "Timing"], id: \.self) { name in
                        TabButton(title: name, badge: name == "Headers" ? r.headers.count : name == "Cookies" ? r.cookies.count : 0,
                                  selected: tab == name) { tab = name }
                            .fixedSize()
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10).padding(.bottom, 6)
            }
            Rectangle().fill(t.p.divider).frame(height: 0.5)
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(t.p.surface.opacity(t.isDark ? 0.55 : 0.85)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(t.p.border, lineWidth: 0.5))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var shownText: String { pretty ? (toolbox.responsePretty ?? toolbox.responseText) : toolbox.responseText }

    private func metric(_ text: String, _ symbol: String) -> some View {
        Label(text, systemImage: symbol).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(t.p.secondary).labelStyle(.titleAndIcon)
            .lineLimit(1).fixedSize()
    }

    private func duration(_ seconds: Double) -> String {
        seconds < 1 ? "\(Int((seconds * 1000).rounded())) ms" : String(format: "%.2f s", seconds)
    }

    @ViewBuilder private var content: some View {
        if toolbox.sending {
            VStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Sending…").font(.system(size: 12)).foregroundStyle(t.p.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = toolbox.responseError {
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 22, weight: .light)).foregroundStyle(t.danger)
                Text(error).font(.system(size: 12.5)).foregroundStyle(t.p.primary).multilineTextAlignment(.center).frame(maxWidth: 420)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let r = toolbox.response {
            switch tab {
            case "Headers": headers(r)
            case "Cookies": cookies(r)
            case "Timing": timing(r)
            default:
                if r.isImage, let image = NSImage(data: r.body) {
                    Image(nsImage: image).resizable().scaledToFit().padding(16)
                } else if r.body.isEmpty {
                    Text("The answer has no body.").font(.system(size: 12)).foregroundStyle(t.p.tertiary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    CodeTextView(text: .constant(shownText),
                                 language: r.isJSON ? .json : (r.isXML || r.isHTML) ? .xml : .plain, editable: false)
                }
            }
        } else {
            VStack(spacing: 6) {
                Image(systemName: "paperplane").font(.system(size: 22, weight: .light)).foregroundStyle(t.p.tertiary)
                Text("Type a URL and press Send (⌘↩).").font(.system(size: 12.5)).foregroundStyle(t.p.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func headers(_ r: RequestResponse) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                pairs("Answer", r.headers)
                if !r.redirects.isEmpty { pairs("Redirects", r.redirects.enumerated().map { ("\($0.offset + 1)", $0.element) }) }
                pairs("Sent", r.sentHeaders)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func pairs(_ title: String, _ items: [(name: String, value: String)]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title.uppercased()).font(Brand.display(10.5, weight: .bold)).tracking(0.7).foregroundStyle(t.p.tertiary)
            ForEach(items.indices, id: \.self) { i in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(items[i].name).font(.system(size: 12, weight: .semibold, design: .monospaced)).foregroundStyle(t.accentText)
                        .frame(width: 190, alignment: .leading).lineLimit(1).truncationMode(.middle)
                    Text(items[i].value).font(.system(size: 12, design: .monospaced)).foregroundStyle(t.p.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .textSelection(.enabled)
            }
        }
    }

    private func cookies(_ r: RequestResponse) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if r.cookies.isEmpty {
                    Text("This answer set no cookies.").font(.system(size: 12)).foregroundStyle(t.p.tertiary)
                }
                ForEach(r.cookies.indices, id: \.self) { i in
                    let c = r.cookies[i]
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(c.name) = \(c.value)").font(.system(size: 12, design: .monospaced)).foregroundStyle(t.p.primary)
                            .textSelection(.enabled)
                        Text([c.domain, c.path, c.expiresDate.map { "until " + $0.formatted(date: .abbreviated, time: .shortened) } ?? "for this session",
                              c.isSecure ? "secure" : nil, c.isHTTPOnly ? "HTTP only" : nil].compactMap { $0 }.joined(separator: " · "))
                            .font(.system(size: 11)).foregroundStyle(t.p.tertiary)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func timing(_ r: RequestResponse) -> some View {
        let parts: [(String, Double?)] = [("Finding the server (DNS)", r.timing.dns), ("Connecting", r.timing.connect),
                                          ("Securing (TLS)", r.timing.tls), ("Waiting for the answer", r.timing.waiting),
                                          ("Downloading", r.timing.download)]
        let longest = max(0.001, parts.compactMap(\.1).max() ?? 0.001)
        return VStack(alignment: .leading, spacing: 9) {
            ForEach(parts.indices, id: \.self) { i in
                HStack(spacing: 10) {
                    Text(parts[i].0).font(.system(size: 12)).foregroundStyle(t.p.secondary).frame(width: 170, alignment: .leading)
                    GeometryReader { g in
                        RoundedRectangle(cornerRadius: 3).fill(t.accent.opacity(0.75))
                            .frame(width: max(2, g.size.width * CGFloat((parts[i].1 ?? 0) / longest)), height: 8)
                            .frame(maxHeight: .infinity)
                    }
                    .frame(height: 14)
                    Text(parts[i].1.map(duration) ?? "–").font(.system(size: 12).monospacedDigit()).foregroundStyle(t.p.primary)
                        .frame(width: 70, alignment: .trailing)
                }
            }
            HStack {
                Text("In all").font(.system(size: 12, weight: .semibold))
                Spacer()
                Text(duration(r.duration)).font(.system(size: 12, weight: .semibold).monospacedDigit())
            }
            .foregroundStyle(t.p.primary)
            Text("Times are for the last connection. A reused connection skips DNS, connecting and TLS.")
                .font(.system(size: 11)).foregroundStyle(t.p.tertiary)
            Spacer(minLength: 0)
        }
        .padding(16)
    }

    private func save() {
        guard let r = toolbox.response else { return }
        let panel = NSSavePanel()
        var name = r.url?.lastPathComponent ?? "response"
        if name.isEmpty || name == "/" { name = "response" }
        if (name as NSString).pathExtension.isEmpty {
            name += r.isJSON ? ".json" : r.isHTML ? ".html" : r.isXML ? ".xml" : r.isImage ? "." + (r.contentType.split(separator: "/").last.map(String.init) ?? "png") : ".txt"
        }
        panel.nameFieldStringValue = name
        panel.canCreateDirectories = true
        let data = pretty && toolbox.responsePretty != nil ? Data(shownText.utf8) : r.body
        let write = { (response: NSApplication.ModalResponse) in
            guard response == .OK, let url = panel.url else { return }
            try? data.write(to: url, options: .atomic)
        }
        if let window = toolbox.toolboxWindow { panel.beginSheetModal(for: window, completionHandler: write) } else { write(panel.runModal()) }
    }
}

// MARK: - History and saved requests

private struct RequestList: View {
    @Bindable var toolbox: ToolboxController
    @State private var saved = false
    @Environment(\.settingsTheme) private var t

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                SettingsSegmented(label: "List", options: [(false, "History"), (true, "Saved")], selection: $saved)
                Spacer(minLength: 0)
            }
            .padding(10)
            Rectangle().fill(t.p.divider).frame(height: 0.5)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if saved {
                        if toolbox.preferences.saved.isEmpty { empty("Requests you save appear here.") }
                        ForEach(toolbox.preferences.saved) { draft in
                            RequestRow(method: draft.method, title: draft.name, detail: draft.url, status: nil) { toolbox.restore(draft) }
                                .contextMenu {
                                    Button("Delete") { toolbox.preferences.saved.removeAll { $0.id == draft.id } }
                                }
                        }
                    } else {
                        if toolbox.preferences.history.isEmpty { empty("Requests you send appear here.") }
                        ForEach(toolbox.preferences.history) { entry in
                            RequestRow(method: entry.draft.method, title: entry.draft.summary,
                                       detail: entry.date.formatted(date: .omitted, time: .shortened)
                                           + (entry.duration.map { " · \(Int(($0 * 1000).rounded())) ms" } ?? ""),
                                       status: entry.status, failed: entry.status == nil) { toolbox.restore(entry.draft) }
                                .contextMenu {
                                    Button("Delete") { toolbox.preferences.history.removeAll { $0.id == entry.id } }
                                    Button("Save…") { toolbox.restore(entry.draft); toolbox.saveRequest(named: entry.draft.summary) }
                                }
                        }
                    }
                }
                .padding(6)
            }
            if !saved, !toolbox.preferences.history.isEmpty {
                Rectangle().fill(t.p.divider).frame(height: 0.5)
                Button("Clear History") { toolbox.preferences.history = [] }
                    .buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(t.p.secondary)
                    .frame(height: 30)
            }
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(t.p.surface.opacity(t.isDark ? 0.55 : 0.85)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(t.p.border, lineWidth: 0.5))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func empty(_ text: String) -> some View {
        Text(text).font(.system(size: 11.5)).foregroundStyle(t.p.tertiary).padding(10)
    }
}

private struct RequestRow: View {
    var method: String
    var title: String
    var detail: String
    var status: Int?
    var failed = false
    var action: () -> Void
    @Environment(\.settingsTheme) private var t
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 8) {
                Text(method.prefix(4)).font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(MethodStyle.colour(method, dark: t.isDark))
                    .frame(width: 34, alignment: .leading).padding(.top, 2)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title.isEmpty ? "Untitled" : title).font(.system(size: 12)).foregroundStyle(t.p.primary)
                        .lineLimit(1).truncationMode(.middle)
                    HStack(spacing: 5) {
                        if let status {
                            Text("\(status)").font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(MethodStyle.status(status, dark: t.isDark))
                        } else if failed {
                            Text("failed").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(MethodStyle.status(nil, dark: t.isDark))
                        }
                        Text(detail).font(.system(size: 10.5)).foregroundStyle(t.p.tertiary).lineLimit(1).truncationMode(.middle)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovered ? t.p.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

private struct CurlImportSheet: View {
    var toolbox: ToolboxController
    @State private var text = ""
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.settingsTheme) private var t

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Import cURL").font(Brand.display(17))
            Text("Paste a curl command, such as one from Copy as cURL in Developer Tools.")
                .font(.system(size: 12)).foregroundStyle(t.p.secondary)
            CodeTextView(text: $text, language: .plain, placeholder: "curl https://api.example.com -H 'Accept: application/json'", wraps: true)
                .frame(height: 160)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(t.p.inputFill))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(t.p.border, lineWidth: 0.5))
            if let error { Text(error).font(.system(size: 11.5)).foregroundStyle(t.danger) }
            HStack {
                Spacer()
                SettingsButton(title: "Cancel") { dismiss() }
                SettingsButton(title: "Import", style: .accent) {
                    do { try toolbox.importCurl(text); dismiss() } catch { self.error = error.localizedDescription }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear {
            if let clip = NSPasteboard.general.string(forType: .string), clip.trimmingCharacters(in: .whitespaces).hasPrefix("curl ") { text = clip }
        }
    }
}
