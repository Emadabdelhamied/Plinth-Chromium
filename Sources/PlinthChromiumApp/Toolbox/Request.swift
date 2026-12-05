import Foundation
import UniformTypeIdentifiers

/// One request in the Request tool: what Postman would call a request, kept simple.
struct RequestDraft: Codable, Equatable, Identifiable, Sendable {
    struct Field: Codable, Equatable, Identifiable, Sendable {
        var id = UUID()
        var enabled = true
        var name = ""
        var value = ""
        /// Multipart forms: a file's path instead of a value.
        var file: String?
        /// Variables: its value lives only until Lintel quits, never on disk.
        var secret = false

        init(_ name: String = "", _ value: String = "", enabled: Bool = true, file: String? = nil, secret: Bool = false) {
            self.name = name
            self.value = value
            self.enabled = enabled
            self.file = file
            self.secret = secret
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
            enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
            name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
            value = (try? c.decodeIfPresent(String.self, forKey: .value)) ?? ""
            file = try? c.decodeIfPresent(String.self, forKey: .file)
            secret = (try? c.decodeIfPresent(Bool.self, forKey: .secret)) ?? false
        }

        var isBlank: Bool { name.trimmingCharacters(in: .whitespaces).isEmpty && value.isEmpty && file == nil }
    }

    enum BodyKind: String, Codable, CaseIterable, Sendable {
        case none, json, text, xml, form, multipart, binary
        var title: String {
            switch self {
            case .none: "None"
            case .json: "JSON"
            case .text: "Text"
            case .xml: "XML"
            case .form: "Form (URL-encoded)"
            case .multipart: "Multipart form"
            case .binary: "File"
            }
        }
        var contentType: String? {
            switch self {
            case .none, .multipart, .binary: nil
            case .json: "application/json"
            case .text: "text/plain; charset=utf-8"
            case .xml: "application/xml"
            case .form: "application/x-www-form-urlencoded"
            }
        }
    }

    struct Body: Codable, Equatable, Sendable {
        var kind: BodyKind = .none
        var text = ""
        var fields: [Field] = []
        var file: String?
    }

    enum AuthKind: String, Codable, CaseIterable, Sendable {
        case none, bearer, basic, apiKey
        var title: String {
            switch self {
            case .none: "No auth"
            case .bearer: "Bearer token"
            case .basic: "Basic auth"
            case .apiKey: "API key"
            }
        }
    }

    struct Auth: Codable, Equatable, Sendable {
        var kind: AuthKind = .none
        var token = ""
        var username = ""
        var password = ""
        var keyName = "X-API-Key"
        var keyValue = ""
        /// API key: in the query instead of a header.
        var inQuery = false
    }

    static let methods = ["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS"]

    var id = UUID()
    var name = ""
    var method = "GET"
    var url = ""
    var params: [Field] = []
    var headers: [Field] = []
    var body = Body()
    var auth = Auth()
    var timeout: Double = 30
    var followRedirects = true
    /// Self-signed certificates, for servers on this Mac or the local network only.
    var trustLocalCertificates = false

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = RequestDraft()
        func v<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback }
        id = v(.id, d.id)
        name = v(.name, d.name)
        method = v(.method, d.method)
        url = v(.url, d.url)
        params = v(.params, d.params)
        headers = v(.headers, d.headers)
        body = v(.body, d.body)
        auth = v(.auth, d.auth)
        timeout = v(.timeout, d.timeout)
        followRedirects = v(.followRedirects, d.followRedirects)
        trustLocalCertificates = v(.trustLocalCertificates, d.trustLocalCertificates)
    }

    /// For the history list: "GET api.example.com/users".
    var summary: String {
        let shown = url.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
        return name.isEmpty ? shown : name
    }

    static let secretHeaders: Set<String> = ["authorization", "proxy-authorization", "cookie", "x-api-key", "x-auth-token", "api-key",
                                             "x-access-token", "x-csrf-token", "x-xsrf-token"]

    /// Without passwords, tokens and keys: what history and the saved draft keep on disk.
    var withoutSecrets: RequestDraft {
        var copy = self
        copy.auth.token = ""
        copy.auth.password = ""
        copy.auth.keyValue = ""
        copy.headers = headers.map { h in
            var h = h
            if Self.secretHeaders.contains(h.name.lowercased()) || h.name.lowercased() == auth.keyName.lowercased() { h.value = "" }
            return h
        }
        if auth.kind == .apiKey, auth.inQuery {
            copy.params = params.map { p in var p = p; if p.name == auth.keyName { p.value = "" }; return p }
        }
        return copy
    }
}

/// `{{name}}` in a request, replaced from the variables, plus a few that make themselves.
struct RequestVariables: Sendable {
    var values: [String: String]

    init(_ fields: [RequestDraft.Field]) {
        var values: [String: String] = [:]
        for f in fields where f.enabled && !f.name.trimmingCharacters(in: .whitespaces).isEmpty {
            values[f.name.trimmingCharacters(in: .whitespaces)] = f.value
        }
        self.values = values
    }

    static let builtIns = ["$timestamp", "$isoTimestamp", "$uuid", "$randomInt"]

    /// Names in the text that have no value.
    func missing(in text: String) -> [String] {
        names(in: text).filter { values[$0] == nil && !Self.builtIns.contains($0) }
    }

    func names(in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"\{\{\s*([^{}\s]+)\s*\}\}"#) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
    }

    func apply(_ text: String, now: Date = Date()) -> String {
        guard text.contains("{{"), let regex = try? NSRegularExpression(pattern: #"\{\{\s*([^{}\s]+)\s*\}\}"#) else { return text }
        let ns = text as NSString
        var out = ""
        var last = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            let name = ns.substring(with: match.range(at: 1))
            out += value(name, now: now) ?? ns.substring(with: match.range)
            last = NSMaxRange(match.range)
        }
        return out + ns.substring(from: last)
    }

    private func value(_ name: String, now: Date) -> String? {
        if let v = values[name] { return v }
        switch name {
        case "$timestamp": return String(Int(now.timeIntervalSince1970))
        case "$isoTimestamp": return ISO8601DateFormatter().string(from: now)
        case "$uuid": return UUID().uuidString.lowercased()
        case "$randomInt": return String(Int.random(in: 0...1000))
        default: return nil
        }
    }
}

/// A draft made ready to send: variables filled in, the URL built, auth and body in place.
struct PreparedRequest {
    var request: URLRequest
    var followRedirects: Bool
    var trustLocalCertificates: Bool

    enum Failure: LocalizedError, Equatable {
        case badURL(String)
        case missingFile(String)
        var errorDescription: String? {
            switch self {
            case .badURL(let url): url.isEmpty ? "Type a URL to send the request to." : "“\(url)” isn't a URL Lintel can send to."
            case .missingFile(let path): "Lintel can't read the file at \(path)."
            }
        }
    }

    static func prepare(_ draft: RequestDraft, variables: RequestVariables, boundary: String = "LintelBoundary-" + UUID().uuidString,
                        readFile: (String) -> Data? = { FileManager.default.contents(atPath: $0) }) throws -> PreparedRequest {
        let v = { (s: String) in variables.apply(s) }
        var address = v(draft.url).trimmingCharacters(in: .whitespacesAndNewlines)
        if !address.isEmpty, !address.contains("://") {
            // Like a browser: no scheme means http on this Mac, https elsewhere.
            let host = address.split(separator: "/").first.map(String.init) ?? address
            address = (isLocal(host: host.split(separator: ":").first.map(String.init) ?? host) ? "http://" : "https://") + address
        }
        guard var components = URLComponents(string: address) ?? URLComponents(string: address.addingPercentEncoding(
            withAllowedCharacters: .urlFragmentAllowed.union(CharacterSet(charactersIn: "#")))
            ?? address), let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme), components.host?.isEmpty == false
        else { throw Failure.badURL(draft.url) }

        var query = components.queryItems ?? []
        for p in draft.params where p.enabled && !p.name.isEmpty { query.append(URLQueryItem(name: v(p.name), value: v(p.value))) }
        if draft.auth.kind == .apiKey, draft.auth.inQuery, !draft.auth.keyName.isEmpty {
            query.append(URLQueryItem(name: v(draft.auth.keyName), value: v(draft.auth.keyValue)))
        }
        if !query.isEmpty {
            components.queryItems = query
            // "+" in a value means a space to most servers: encode it.
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = components.url else { throw Failure.badURL(draft.url) }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: max(1, draft.timeout))
        request.httpMethod = draft.method.uppercased()
        var names = Set<String>()
        for h in draft.headers where h.enabled && !h.name.trimmingCharacters(in: .whitespaces).isEmpty {
            let name = v(h.name).trimmingCharacters(in: .whitespaces)
            request.addValue(v(h.value), forHTTPHeaderField: name)
            names.insert(name.lowercased())
        }
        switch draft.auth.kind {
        case .none: break
        case .bearer:
            if !names.contains("authorization") { request.setValue("Bearer " + v(draft.auth.token), forHTTPHeaderField: "Authorization") }
        case .basic:
            let pair = Data((v(draft.auth.username) + ":" + v(draft.auth.password)).utf8).base64EncodedString()
            if !names.contains("authorization") { request.setValue("Basic " + pair, forHTTPHeaderField: "Authorization") }
        case .apiKey:
            if !draft.auth.inQuery, !draft.auth.keyName.isEmpty { request.setValue(v(draft.auth.keyValue), forHTTPHeaderField: v(draft.auth.keyName)) }
        }

        // GET and HEAD go without a body, as browsers send them (URLSession fails some of them when redirected).
        if !["GET", "HEAD"].contains(request.httpMethod ?? "GET") {
            var contentType = draft.body.kind.contentType
            switch draft.body.kind {
            case .none: break
            case .json, .text, .xml:
                request.httpBody = Data(v(draft.body.text).utf8)
            case .form:
                let pairs = draft.body.fields.filter { $0.enabled && !$0.name.isEmpty }
                    .map { formEncode(v($0.name)) + "=" + formEncode(v($0.value)) }
                request.httpBody = Data(pairs.joined(separator: "&").utf8)
            case .multipart:
                var data = Data()
                for f in draft.body.fields where f.enabled && !f.name.isEmpty {
                    data.append(Data("--\(boundary)\r\n".utf8))
                    if let path = f.file {
                        guard let contents = readFile(path) else { throw Failure.missingFile(path) }
                        let file = (path as NSString).lastPathComponent
                        data.append(Data("Content-Disposition: form-data; name=\"\(quoted(v(f.name)))\"; filename=\"\(quoted(file))\"\r\n".utf8))
                        data.append(Data("Content-Type: \(mimeType(for: path))\r\n\r\n".utf8))
                        data.append(contents)
                    } else {
                        data.append(Data("Content-Disposition: form-data; name=\"\(quoted(v(f.name)))\"\r\n\r\n".utf8))
                        data.append(Data(v(f.value).utf8))
                    }
                    data.append(Data("\r\n".utf8))
                }
                data.append(Data("--\(boundary)--\r\n".utf8))
                request.httpBody = data
                contentType = "multipart/form-data; boundary=\(boundary)"
            case .binary:
                guard let path = draft.body.file else { break }
                guard let contents = readFile(path) else { throw Failure.missingFile(path) }
                request.httpBody = contents
                contentType = mimeType(for: path)
            }
            if let contentType, !names.contains("content-type") { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        }
        if !names.contains("accept") { request.setValue("*/*", forHTTPHeaderField: "Accept") }
        return PreparedRequest(request: request, followRedirects: draft.followRedirects,
                               trustLocalCertificates: draft.trustLocalCertificates)
    }

    static func formEncode(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._*")
        return (s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s).replacingOccurrences(of: "%20", with: "+")
    }

    static func quoted(_ s: String) -> String { s.replacingOccurrences(of: "\"", with: "%22").replacingOccurrences(of: "\r\n", with: " ") }

    static func mimeType(for path: String) -> String {
        UTType(filenameExtension: (path as NSString).pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    }

    /// This Mac or the local network: the only places a self-signed certificate may be trusted.
    static func isLocal(host: String) -> Bool {
        let h = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if ["localhost", "127.0.0.1", "::1", "0.0.0.0"].contains(h) || h.hasSuffix(".localhost") || h.hasSuffix(".local") { return true }
        let parts = h.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        return parts[0] == 10 || parts[0] == 127 || (parts[0] == 192 && parts[1] == 168) || (parts[0] == 172 && (16...31).contains(parts[1]))
            || (parts[0] == 169 && parts[1] == 254)
    }
}

// MARK: - cURL and Dart

enum RequestCode {
    /// Words of a shell command, with quotes, escapes and line continuations as a shell reads them.
    static func shellWords(_ command: String) -> [String] {
        var words: [String] = []
        var word = ""
        var inWord = false
        var quote: Character?
        var chars = Array(command.replacingOccurrences(of: "\\\r\n", with: " ").replacingOccurrences(of: "\\\n", with: " "))
        // Windows' cmd uses ^ for continuations.
        chars = Array(String(chars).replacingOccurrences(of: "^\n", with: " "))
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if let q = quote {
                if c == q { quote = nil }
                else if c == "\\", q == "\"", i + 1 < chars.count, "\"\\$`".contains(chars[i + 1]) { word.append(chars[i + 1]); i += 1 }
                else { word.append(c) }
            } else if c == "'" || c == "\"" {
                quote = c
                inWord = true
            } else if c == "$", i + 1 < chars.count, chars[i + 1] == "'" {
                // $'…' with \n and \t.
                i += 2
                while i < chars.count, chars[i] != "'" {
                    if chars[i] == "\\", i + 1 < chars.count {
                        i += 1
                        switch chars[i] { case "n": word.append("\n"); case "t": word.append("\t"); case "r": word.append("\r"); default: word.append(chars[i]) }
                    } else { word.append(chars[i]) }
                    i += 1
                }
                inWord = true
            } else if c == "\\", i + 1 < chars.count {
                word.append(chars[i + 1]); i += 1; inWord = true
            } else if c.isWhitespace {
                if inWord { words.append(word); word = ""; inWord = false }
            } else {
                word.append(c); inWord = true
            }
            i += 1
        }
        if inWord { words.append(word) }
        return words
    }

    enum ImportFailure: LocalizedError {
        case notCurl
        case noURL
        var errorDescription: String? {
            switch self {
            case .notCurl: "That isn't a curl command."
            case .noURL: "The curl command has no URL."
            }
        }
    }

    static func fromCurl(_ command: String) throws -> RequestDraft {
        var words = shellWords(command.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let first = words.first, first == "curl" || first.hasSuffix("/curl") else { throw ImportFailure.notCurl }
        words.removeFirst()
        var draft = RequestDraft()
        var method: String?
        var data: [String] = []
        var form: [RequestDraft.Field] = []
        var asQuery = false
        var url: String?
        var i = 0
        func next() -> String? { i += 1; return i < words.count ? words[i] : nil }
        while i < words.count {
            var w = words[i]
            var attached: String?
            // -XPOST, -H'…' and --data=… forms.
            if w.hasPrefix("--"), let eq = w.firstIndex(of: "=") { attached = String(w[w.index(after: eq)...]); w = String(w[..<eq]) }
            else if w.count > 2, w.hasPrefix("-"), !w.hasPrefix("--"), "XHdFuAbem".contains(w[w.index(w.startIndex, offsetBy: 1)]) {
                attached = String(w.dropFirst(2)); w = String(w.prefix(2))
            }
            let value = { attached ?? next() }
            switch w {
            case "-X", "--request": method = value()?.uppercased()
            case "-H", "--header":
                if let h = value(), let colon = h.firstIndex(of: ":") {
                    let name = h[..<colon].trimmingCharacters(in: .whitespaces)
                    let v = h[h.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    if name.lowercased() == "authorization", v.lowercased().hasPrefix("bearer ") {
                        draft.auth.kind = .bearer
                        draft.auth.token = String(v.dropFirst(7))
                    } else {
                        draft.headers.append(.init(name, v))
                    }
                }
            case "-d", "--data", "--data-raw", "--data-binary", "--data-ascii", "--json":
                if let d = value() {
                    if d.hasPrefix("@"), w != "--data-raw" {
                        draft.body.kind = .binary
                        draft.body.file = (String(d.dropFirst()) as NSString).expandingTildeInPath
                    } else { data.append(d) }
                }
                if w == "--json" {
                    draft.headers.append(.init("Content-Type", "application/json"))
                    draft.headers.append(.init("Accept", "application/json"))
                }
            case "--data-urlencode":
                if let d = value() {
                    if let eq = d.firstIndex(of: "=") {
                        data.append(PreparedRequest.formEncode(String(d[..<eq])) + "=" + PreparedRequest.formEncode(String(d[d.index(after: eq)...])))
                    } else { data.append(PreparedRequest.formEncode(d)) }
                }
            case "-F", "--form", "--form-string":
                if let f = value(), let eq = f.firstIndex(of: "=") {
                    let name = String(f[..<eq]), v = String(f[f.index(after: eq)...])
                    if v.hasPrefix("@"), w != "--form-string" {
                        let path = v.dropFirst().split(separator: ";").first.map(String.init) ?? ""
                        form.append(.init(name, "", file: (path as NSString).expandingTildeInPath))
                    } else { form.append(.init(name, v)) }
                }
            case "-u", "--user":
                if let u = value() {
                    draft.auth.kind = .basic
                    let parts = u.split(separator: ":", maxSplits: 1).map(String.init)
                    draft.auth.username = parts.first ?? ""
                    draft.auth.password = parts.count > 1 ? parts[1] : ""
                }
            case "-A", "--user-agent": if let a = value() { draft.headers.append(.init("User-Agent", a)) }
            case "-b", "--cookie": if let c = value() { draft.headers.append(.init("Cookie", c)) }
            case "-e", "--referer": if let r = value() { draft.headers.append(.init("Referer", r)) }
            case "--url": url = value()
            case "-G", "--get": asQuery = true
            case "-I", "--head": method = "HEAD"
            case "-L", "--location": draft.followRedirects = true
            case "-k", "--insecure": draft.trustLocalCertificates = true
            case "-m", "--max-time": if let t = value().flatMap(Double.init) { draft.timeout = t }
            case "--connect-timeout", "-o", "--output", "-w", "--write-out", "--retry", "-x", "--proxy", "--cacert", "--cert", "--key",
                 "-r", "--range", "-T", "--upload-file", "--limit-rate", "--max-redirs", "-K", "--config":
                _ = value()
            default:
                if !w.hasPrefix("-"), url == nil { url = w }
            }
            i += 1
        }
        guard let url else { throw ImportFailure.noURL }
        draft.url = url
        // -G sends the data in the query: as rows, decoded, so "+" stays a space.
        var queryData: [RequestDraft.Field] = []
        if asQuery, !data.isEmpty {
            queryData = formFields(data.joined(separator: "&"))
            data = []
        }
        if !form.isEmpty {
            draft.body = .init(kind: .multipart, fields: form)
        } else if !data.isEmpty {
            let text = data.joined(separator: "&")
            let type = draft.headers.first { $0.name.lowercased() == "content-type" }?.value.lowercased() ?? ""
            if type.contains("json") || (type.isEmpty && (try? OrderedJSON.parse(text)) != nil && (text.hasPrefix("{") || text.hasPrefix("["))) {
                draft.body = .init(kind: .json, text: text)
            } else if type.contains("xml") {
                draft.body = .init(kind: .xml, text: text)
            } else if type.isEmpty || type.contains("x-www-form-urlencoded") {
                draft.body = .init(kind: .form, fields: formFields(text))
            } else {
                draft.body = .init(kind: .text, text: text)
            }
        }
        draft.method = method ?? (draft.body.kind == .none ? "GET" : "POST")
        // The query becomes rows, so it can be edited.
        if let components = URLComponents(string: draft.url), let items = components.queryItems, !items.isEmpty, !draft.url.contains("{{") {
            var base = components
            base.query = nil
            if let s = base.string {
                draft.url = s
                draft.params = items.map { .init($0.name, $0.value ?? "") }
            }
        }
        draft.params += queryData
        return draft
    }

    /// "a=1&b=two+words" as rows, decoded.
    static func formFields(_ text: String) -> [RequestDraft.Field] {
        text.split(separator: "&").map { pair in
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                .map { String($0).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String($0) }
            return .init(parts.first ?? "", parts.count > 1 ? parts[1] : "")
        }
    }

    /// The request as a curl command, with variables filled in.
    static func curl(_ prepared: PreparedRequest, draft: RequestDraft) -> String {
        let request = prepared.request
        var parts = ["curl"]
        if let method = request.httpMethod, method != "GET" { parts.append(method == "HEAD" ? "--head" : "-X \(method)") }
        parts.append(shellQuoted(request.url?.absoluteString ?? ""))
        for (name, value) in (request.allHTTPHeaderFields ?? [:]).sorted(by: { $0.key < $1.key }) where name != "Accept" || value != "*/*" {
            parts.append("-H " + shellQuoted("\(name): \(value)"))
        }
        if draft.body.kind == .multipart {
            for f in draft.body.fields where f.enabled && !f.name.isEmpty {
                parts.append("-F " + shellQuoted(f.file.map { "\(f.name)=@\($0)" } ?? "\(f.name)=\(f.value)"))
            }
            parts.removeAll { $0.hasPrefix("-H 'Content-Type: multipart") }
        } else if draft.body.kind == .binary, let file = draft.body.file {
            parts.append("--data-binary " + shellQuoted("@" + file))
        } else if let body = request.httpBody, !body.isEmpty {
            parts.append("--data-raw " + shellQuoted(String(decoding: body, as: UTF8.self)))
        }
        if draft.followRedirects { parts.append("-L") }
        if draft.trustLocalCertificates { parts.append("-k") }
        return parts.joined(separator: " \\\n  ")
    }

    static func shellQuoted(_ s: String) -> String {
        s.allSatisfy({ $0.isLetter || $0.isNumber || "-_./:=@%+,".contains($0) }) && !s.isEmpty
            ? s : "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    enum DartClient: String, CaseIterable { case http, dio }

    /// The request in Dart, with package:http or Dio.
    static func dart(_ prepared: PreparedRequest, draft: RequestDraft, client: DartClient) -> String {
        let request = prepared.request
        let method = request.httpMethod ?? "GET"
        let url = request.url?.absoluteString ?? ""
        var headers = (request.allHTTPHeaderFields ?? [:]).filter { !($0.key == "Accept" && $0.value == "*/*") }
        if draft.body.kind == .multipart { headers = headers.filter { $0.key.lowercased() != "content-type" } }
        let headerLines = headers.sorted { $0.key < $1.key }.map { "    \(dartString($0.key)): \(dartString($0.value))," }
        let bodyText = request.httpBody.map { String(decoding: $0, as: UTF8.self) }
        var lines: [String] = []
        switch client {
        case .http:
            lines.append("import 'package:http/http.dart' as http;")
            lines.append("")
            lines.append("Future<void> main() async {")
            if draft.body.kind == .multipart {
                lines.append("  final request = http.MultipartRequest(\(dartString(method)), Uri.parse(\(dartString(url))));")
                if !headerLines.isEmpty { lines.append("  request.headers.addAll({"); lines += headerLines.map { "  " + $0 }; lines.append("  });") }
                for f in draft.body.fields where f.enabled && !f.name.isEmpty {
                    if let file = f.file { lines.append("  request.files.add(await http.MultipartFile.fromPath(\(dartString(f.name)), \(dartString(file))));") }
                    else { lines.append("  request.fields[\(dartString(f.name))] = \(dartString(f.value));") }
                }
                lines.append("  final response = await http.Response.fromStream(await request.send());")
            } else {
                lines.append("  final request = http.Request(\(dartString(method)), Uri.parse(\(dartString(url))));")
                if !headerLines.isEmpty { lines.append("  request.headers.addAll({"); lines += headerLines.map { "  " + $0 }; lines.append("  });") }
                if draft.body.kind == .binary, let file = draft.body.file {
                    lines.insert("import 'dart:io';", at: 0)
                    lines.append("  request.bodyBytes = await File(\(dartString(file))).readAsBytes();")
                } else if let bodyText, !bodyText.isEmpty {
                    lines.append("  request.body = \(dartString(bodyText));")
                }
                lines.append("  final response = await http.Response.fromStream(await request.send());")
            }
            lines.append("  print('${response.statusCode} ${response.reasonPhrase}');")
            lines.append("  print(response.body);")
            lines.append("}")
        case .dio:
            lines.append("import 'package:dio/dio.dart';")
            lines.append("")
            lines.append("Future<void> main() async {")
            lines.append("  final dio = Dio();")
            var data = "null"
            if draft.body.kind == .multipart {
                lines.append("  final data = FormData.fromMap({")
                for f in draft.body.fields where f.enabled && !f.name.isEmpty {
                    lines.append("    \(dartString(f.name)): " + (f.file.map { "await MultipartFile.fromFile(\(dartString($0)))" } ?? dartString(f.value)) + ",")
                }
                lines.append("  });")
                data = "data"
            } else if draft.body.kind == .binary, let file = draft.body.file {
                lines.insert("import 'dart:io';", at: 0)
                lines.append("  final data = File(\(dartString(file))).openRead();")
                data = "data"
            } else if let bodyText, !bodyText.isEmpty {
                data = dartString(bodyText)
            }
            lines.append("  final response = await dio.request<String>(")
            lines.append("    \(dartString(url)),")
            if data != "null" { lines.append("    data: \(data),") }
            lines.append("    options: Options(")
            lines.append("      method: \(dartString(method)),")
            if !headerLines.isEmpty { lines.append("      headers: {"); lines += headerLines.map { "    " + $0 }; lines.append("      },") }
            if !draft.followRedirects { lines.append("      followRedirects: false,") }
            lines.append("      validateStatus: (_) => true,")
            lines.append("    ),")
            lines.append("  );")
            lines.append("  print('${response.statusCode} ${response.statusMessage}');")
            lines.append("  print(response.data);")
            lines.append("}")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// A Dart string literal: raw when it has quotes or backslashes and no line breaks.
    static func dartString(_ s: String) -> String {
        if s.contains("\n") {
            let escaped = s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'''", with: "\\'\\'\\'")
                .replacingOccurrences(of: "$", with: "\\$")
            return "'''" + escaped + "'''"
        }
        if !s.contains("'") { return "'" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "$", with: "\\$") + "'" }
        if !s.contains("\"") { return "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "$", with: "\\$") + "\"" }
        return "'" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'").replacingOccurrences(of: "$", with: "\\$") + "'"
    }
}
