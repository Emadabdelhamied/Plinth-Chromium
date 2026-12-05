import AppKit
import Foundation

/// Scripted checks of the Toolbox (see DebugSteps.swift).
extension DebugSteps {
    static func runToolbox(_ command: String, _ arg: String, _ app: ChromiumApp) async -> Bool {
        let toolbox = app.toolbox
        /// Waits up to `seconds` for `done`, a tenth of a second at a time.
        func wait(_ seconds: Double, until done: () -> Bool) async {
            let end = Date().addingTimeInterval(seconds)
            while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(100)) }
        }
        /// "@path" reads a file; anything else is the text itself.
        func text(_ arg: String) -> String {
            guard arg.hasPrefix("@") else { return arg }
            return (try? String(contentsOfFile: (String(arg.dropFirst()) as NSString).expandingTildeInPath, encoding: .utf8)) ?? ""
        }
        func lines(_ prefix: String, _ text: String, _ count: Int) {
            for line in text.split(separator: "\n", omittingEmptySubsequences: false).prefix(count) { log("\(prefix)| \(line)") }
        }

        switch command {
        case "toolbox":
            // toolbox [jsonToDart|markdown|request|close]
            if arg == "close" { toolbox.close(); log("toolbox: closed"); return true }
            let tool = ToolboxTool(rawValue: arg) ?? toolbox.selected
            toolbox.open(tool)
            try? await Task.sleep(for: .milliseconds(500))
            log("toolbox: open=\(toolbox.isOpen) tool=\(toolbox.selected.rawValue) frame=\(toolbox.toolboxWindow.map { NSStringFromRect($0.frame) } ?? "-")")
        case "dart":
            // dart <json | @file>: JSON to Dart's input.
            toolbox.dartInput = text(arg)
            switch toolbox.dartResult {
            case .success(let output): log("dart: \(output.fileName) classes=\(output.classNames.joined(separator: ",")) lines=\(output.code.split(separator: "\n").count)")
            case .failure(let failure): log("dart: failed \(failure.description)")
            case nil: log("dart: empty")
            }
        case "dartoption":
            // dartoption <name>=<value>, as in toolbox.json: style=freezed, copyWith=true, rootName=User.
            var options = toolbox.dartOptions
            log(setOption(&options, arg) ? "dartoption: \(arg)" : "dartoption: couldn't set \(arg)")
            toolbox.dartOptions = options
        case "dartcode":
            // dartcode [n]: the first n lines of the Dart (60 by default).
            if case .success(let output) = toolbox.dartResult { lines("dartcode", output.code, Int(arg) ?? 60) } else { log("dartcode: none") }
        case "md":
            // md <path> | page | paste | link <url>: File to Markdown's input; waits for the Markdown.
            if arg == "page" { toolbox.convertFrontPage() }
            else if arg == "paste" { toolbox.convertPasteboard() }
            else if arg.hasPrefix("link ") { toolbox.convertLink(String(arg.dropFirst(5))) }
            else { toolbox.convertMarkdown(.file(URL(fileURLWithPath: (arg as NSString).expandingTildeInPath))) }
            try? await Task.sleep(for: .milliseconds(150))
            await wait(60) { !toolbox.markdownBusy }
            let c = toolbox.markdownConversion
            log("md: kind=\(c?.kind ?? "-") name=\(c?.name ?? "-") blocks=\(c?.document.blocks.count ?? 0) images=\(c?.document.images.count ?? 0) "
                + "chars=\(toolbox.markdownText.count) error=\(toolbox.markdownError ?? "-")")
        case "mdoption":
            // mdoption <name>=<value>: links=reference, tables=html, frontMatter=true…
            var options = toolbox.markdownOptions
            log(setOption(&options, arg) ? "mdoption: \(arg)" : "mdoption: couldn't set \(arg)")
            toolbox.markdownOptions = options
            await wait(60) { !toolbox.markdownBusy }
        case "mdtext":
            // mdtext [n]: the first n lines of the Markdown (60 by default).
            lines("mdtext", toolbox.markdownText, Int(arg) ?? 60)
        case "request":
            // request [METHOD] <url>: sends it and waits for the answer.
            let parts = arg.split(separator: " ", maxSplits: 1).map(String.init)
            if parts.count == 2, RequestDraft.methods.contains(parts[0].uppercased()) {
                toolbox.draft.method = parts[0].uppercased()
                toolbox.draft.url = parts[1]
            } else if !arg.isEmpty {
                toolbox.draft.url = arg
            }
            toolbox.send()
            try? await Task.sleep(for: .milliseconds(100))
            await wait(Double(toolbox.draft.timeout) + 5) { !toolbox.sending }
            if let r = toolbox.response {
                log("request: \(r.status) \(r.statusText) \(Int(r.duration * 1000)) ms \(r.body.count) bytes type=\(r.contentType) "
                    + "redirects=\(r.redirects.count) cookies=\(r.cookies.count) pretty=\(toolbox.responsePretty != nil)")
                lines("response", toolbox.responsePretty ?? toolbox.responseText, 12)
            } else {
                log("request: failed \(toolbox.responseError ?? "-")")
            }
        case "requestcurl":
            // requestcurl <curl command>
            do {
                try toolbox.importCurl(arg)
                let d = toolbox.draft
                log("requestcurl: \(d.method) \(d.url) params=\(d.params.count) headers=\(d.headers.map(\.name)) body=\(d.body.kind.rawValue) "
                    + "auth=\(d.auth.kind.rawValue)")
            } catch { log("requestcurl: \(error.localizedDescription)") }
        case "requestheader":
            // requestheader Name: value
            guard let colon = arg.firstIndex(of: ":") else { return true }
            toolbox.draft.headers.append(.init(String(arg[..<colon]).trimmingCharacters(in: .whitespaces),
                                               String(arg[arg.index(after: colon)...]).trimmingCharacters(in: .whitespaces)))
            log("requestheader: \(toolbox.draft.headers.count) headers")
        case "requestbody":
            // requestbody json|text|xml <text>
            let parts = arg.split(separator: " ", maxSplits: 1).map(String.init)
            guard let kind = parts.first.flatMap(RequestDraft.BodyKind.init(rawValue:)) else { log("requestbody: json, text or xml"); return true }
            toolbox.draft.body.kind = kind
            toolbox.draft.body.text = parts.count > 1 ? text(parts[1]) : ""
            log("requestbody: \(kind.rawValue) \(toolbox.draft.body.text.count) characters")
        case "requestvar":
            // requestvar name=value [secret]
            let secret = arg.hasSuffix(" secret")
            let assignment = secret ? String(arg.dropLast(7)) : arg
            guard let eq = assignment.firstIndex(of: "=") else { return true }
            let name = String(assignment[..<eq])
            toolbox.variables.removeAll { $0.name == name }
            toolbox.variables.append(.init(name, String(assignment[assignment.index(after: eq)...]), secret: secret))
            log("requestvar: \(toolbox.variables.count) variables")
        case "requestcode":
            // requestcode curl|http|dio
            do {
                let prepared = try toolbox.prepared()
                let code = arg == "http" ? RequestCode.dart(prepared, draft: toolbox.draft, client: .http)
                    : arg == "dio" ? RequestCode.dart(prepared, draft: toolbox.draft, client: .dio)
                    : RequestCode.curl(prepared, draft: toolbox.draft)
                lines("requestcode", code, 40)
            } catch { log("requestcode: \(error.localizedDescription)") }
        case "requestnew":
            toolbox.newRequest()
            log("requestnew")
        case "requesthistory":
            for entry in toolbox.preferences.history.prefix(Int(arg) ?? 10) {
                log("requesthistory: \(entry.draft.method) \(entry.draft.url) status=\(entry.status.map(String.init) ?? "-") "
                    + "auth=\(entry.draft.auth.kind.rawValue) token=\(entry.draft.auth.token.isEmpty ? "none" : "kept")")
            }
        case "toolboxsave":
            // Writes toolbox.json now, then prints what it holds (secrets should be gone).
            toolbox.save()
            let url = app.storageDirectory.appendingPathComponent("toolbox.json")
            let saved = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            log("toolboxsave: \(saved.count) characters, secretsOnDisk=\(arg.isEmpty ? "-" : String(saved.contains(arg)))")
        default:
            return false
        }
        return true
    }

    /// Sets one option of a Codable value from "name=value", going through its JSON.
    static func setOption<T: Codable>(_ value: inout T, _ assignment: String) -> Bool {
        let parts = assignment.split(separator: "=", maxSplits: 1).map(String.init)
        guard parts.count == 2, let data = try? JSONEncoder().encode(value),
              var dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], dict[parts[0]] != nil else { return false }
        let raw = parts[1]
        dict[parts[0]] = raw == "true" ? true : raw == "false" ? false : Int(raw).map { $0 as Any } ?? raw
        guard let encoded = try? JSONSerialization.data(withJSONObject: dict),
              let decoded = try? JSONDecoder().decode(T.self, from: encoded) else { return false }
        value = decoded
        return true
    }
}
