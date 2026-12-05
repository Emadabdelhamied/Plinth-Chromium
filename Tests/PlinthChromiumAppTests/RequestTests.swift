import Foundation
import Testing
@testable import PlinthChromiumApp

@Suite struct RequestPrepareTests {
    func prepare(_ draft: RequestDraft, variables: [RequestDraft.Field] = [], files: [String: Data] = [:]) throws -> URLRequest {
        try PreparedRequest.prepare(draft, variables: RequestVariables(variables), boundary: "B", readFile: { files[$0] }).request
    }

    @Test func addressesWithoutASchemeAreFilledInLikeABrowser() throws {
        var draft = RequestDraft()
        draft.url = "localhost:8080/api"
        #expect(try prepare(draft).url?.absoluteString == "http://localhost:8080/api")
        draft.url = "192.168.1.20/x"
        #expect(try prepare(draft).url?.absoluteString == "http://192.168.1.20/x")
        draft.url = "api.example.com/users"
        #expect(try prepare(draft).url?.absoluteString == "https://api.example.com/users")
        draft.url = ""
        #expect(throws: PreparedRequest.Failure.badURL("")) { try prepare(draft) }
        draft.url = "ftp://example.com/file"
        #expect(throws: PreparedRequest.Failure.self) { try prepare(draft) }
    }

    @Test func paramsAndVariablesGoIntoTheQuery() throws {
        var draft = RequestDraft()
        draft.url = "{{base}}/search?lang=en"
        draft.params = [.init("q", "a+b c"), .init("off", "1", enabled: false), .init("page", "{{page}}")]
        let request = try prepare(draft, variables: [.init("base", "https://api.example.com"), .init("page", "2")])
        #expect(request.url?.absoluteString == "https://api.example.com/search?lang=en&q=a%2Bb%20c&page=2")
    }

    @Test func variablesKnowWhatsMissingAndMakeTheirOwn() {
        let variables = RequestVariables([.init("token", "abc"), .init("off", "x", enabled: false), .init(" ", "blank")])
        #expect(variables.missing(in: "{{token}} {{off}} {{ $uuid }} {{nope}}") == ["off", "nope"])
        #expect(variables.apply("Bearer {{ token }}") == "Bearer abc")
        #expect(variables.apply("{{unknown}}") == "{{unknown}}")
        #expect(variables.apply("{{$timestamp}}", now: Date(timeIntervalSince1970: 1_700_000_000)) == "1700000000")
        #expect(variables.apply("{{$isoTimestamp}}", now: Date(timeIntervalSince1970: 0)) == "1970-01-01T00:00:00Z")
        #expect(variables.apply("{{$uuid}}").count == 36)
    }

    @Test func authInEveryKind() throws {
        var draft = RequestDraft()
        draft.url = "https://api.example.com"
        draft.auth.kind = .bearer
        draft.auth.token = "{{t}}"
        #expect(try prepare(draft, variables: [.init("t", "xyz")]).value(forHTTPHeaderField: "Authorization") == "Bearer xyz")

        draft.auth.kind = .basic
        draft.auth.username = "ada"
        draft.auth.password = "pw"
        #expect(try prepare(draft).value(forHTTPHeaderField: "Authorization") == "Basic YWRhOnB3")

        // A header of the person's own wins.
        draft.headers = [.init("Authorization", "Custom 1")]
        #expect(try prepare(draft).value(forHTTPHeaderField: "Authorization") == "Custom 1")
        draft.headers = []

        draft.auth.kind = .apiKey
        draft.auth.keyName = "X-Key"
        draft.auth.keyValue = "k1"
        #expect(try prepare(draft).value(forHTTPHeaderField: "X-Key") == "k1")
        draft.auth.inQuery = true
        draft.auth.keyName = "api_key"
        let request = try prepare(draft)
        #expect(request.url?.query == "api_key=k1")
        #expect(request.value(forHTTPHeaderField: "api_key") == nil)
    }

    @Test func bodiesOfEveryKind() throws {
        var draft = RequestDraft()
        draft.url = "https://api.example.com/items"
        draft.method = "post"
        draft.body = .init(kind: .json, text: #"{"name": "{{name}}"}"#)
        var request = try prepare(draft, variables: [.init("name", "Ada")])
        #expect(request.httpMethod == "POST")
        #expect(request.httpBody == Data(#"{"name": "Ada"}"#.utf8))
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Accept") == "*/*")

        draft.headers = [.init("Content-Type", "application/vnd.api+json"), .init("Accept", "application/json")]
        request = try prepare(draft, variables: [.init("name", "Ada")])
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/vnd.api+json")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        draft.headers = []

        draft.body = .init(kind: .form, fields: [.init("a b", "c&d"), .init("off", "x", enabled: false), .init("e", "f+g")])
        request = try prepare(draft)
        #expect(String(data: request.httpBody ?? Data(), encoding: .utf8) == "a+b=c%26d&e=f%2Bg")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")

        draft.body = .init(kind: .multipart, fields: [.init("name", "Ada"), .init("photo", "", file: "/tmp/p.png")])
        request = try prepare(draft, files: ["/tmp/p.png": Data("PNG".utf8)])
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "multipart/form-data; boundary=B")
        let multipart = String(data: request.httpBody ?? Data(), encoding: .utf8) ?? ""
        #expect(multipart == "--B\r\nContent-Disposition: form-data; name=\"name\"\r\n\r\nAda\r\n"
                + "--B\r\nContent-Disposition: form-data; name=\"photo\"; filename=\"p.png\"\r\nContent-Type: image/png\r\n\r\nPNG\r\n--B--\r\n")
        #expect(throws: PreparedRequest.Failure.missingFile("/tmp/p.png")) { try prepare(draft) }

        draft.body = .init(kind: .binary, file: "/tmp/data.json")
        request = try prepare(draft, files: ["/tmp/data.json": Data("{}".utf8)])
        #expect(request.httpBody == Data("{}".utf8))
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
    }

    @Test func getAndHeadGoWithoutABody() throws {
        var draft = RequestDraft()
        draft.url = "https://api.example.com"
        draft.body = .init(kind: .json, text: "{}")
        for method in ["GET", "HEAD"] {
            draft.method = method
            let request = try prepare(draft)
            #expect(request.httpBody == nil)
            #expect(request.value(forHTTPHeaderField: "Content-Type") == nil)
        }
    }

    @Test func localHostsAreKnown() {
        for host in ["localhost", "127.0.0.1", "[::1]", "dev.localhost", "mac.local", "10.0.0.2", "172.20.1.1", "192.168.0.10", "169.254.3.4"] {
            #expect(PreparedRequest.isLocal(host: host), "\(host)")
        }
        for host in ["example.com", "8.8.8.8", "172.32.0.1", "192.169.0.1", "local.example.com"] {
            #expect(!PreparedRequest.isLocal(host: host), "\(host)")
        }
    }
}

@Suite struct RequestCodeTests {
    @Test func shellWordsReadQuotesAndContinuations() {
        #expect(RequestCode.shellWords(#"curl 'a b' "c \"d\"" e\ f"# + " \\\n  -X POST")
                == ["curl", "a b", "c \"d\"", "e f", "-X", "POST"])
    }

    @Test func importsACurlCommandFromDevTools() throws {
        let draft = try RequestCode.fromCurl(#"""
        curl 'https://api.example.com/users?page=2&q=a%20b' \
          -H 'Authorization: Bearer abc123' \
          -H 'content-type: application/json' \
          --data-raw '{"name":"Ada"}' \
          --compressed -L -k -m 12
        """#)
        #expect(draft.method == "POST")
        #expect(draft.url == "https://api.example.com/users")
        #expect(draft.params.map(\.name) == ["page", "q"])
        #expect(draft.params.map(\.value) == ["2", "a b"])
        #expect(draft.auth.kind == .bearer && draft.auth.token == "abc123")
        #expect(draft.headers.map(\.name) == ["content-type"])
        #expect(draft.body.kind == .json && draft.body.text == #"{"name":"Ada"}"#)
        #expect(draft.followRedirects && draft.trustLocalCertificates)
        #expect(draft.timeout == 12)
    }

    @Test func importsFormsUsersAndMethods() throws {
        let form = try RequestCode.fromCurl("curl -XPUT https://x.example/a -d 'a=1&b=two+words' -u ada:pw")
        #expect(form.method == "PUT")
        #expect(form.body.kind == .form)
        #expect(form.body.fields.map(\.name) == ["a", "b"] && form.body.fields.map(\.value) == ["1", "two words"])
        #expect(form.auth.kind == .basic && form.auth.username == "ada" && form.auth.password == "pw")

        let multipart = try RequestCode.fromCurl("curl https://x.example/up -F name=Ada -F 'photo=@/tmp/p.png;type=image/png'")
        #expect(multipart.method == "POST")
        #expect(multipart.body.kind == .multipart)
        #expect(multipart.body.fields.last?.file == "/tmp/p.png")

        let get = try RequestCode.fromCurl("curl -G https://x.example/s --data-urlencode 'q=a b'")
        #expect(get.method == "GET")
        #expect(get.params.first?.name == "q" && get.params.first?.value == "a b")

        let head = try RequestCode.fromCurl("curl --head https://x.example")
        #expect(head.method == "HEAD")

        #expect(throws: RequestCode.ImportFailure.self) { try RequestCode.fromCurl("wget https://x.example") }
        #expect(throws: RequestCode.ImportFailure.self) { try RequestCode.fromCurl("curl -H 'A: b'") }
    }

    func prepared(_ draft: RequestDraft) throws -> PreparedRequest {
        try PreparedRequest.prepare(draft, variables: RequestVariables([]), boundary: "B", readFile: { _ in Data() })
    }

    @Test func writesCurlThatImportsBack() throws {
        var draft = RequestDraft()
        draft.method = "POST"
        draft.url = "https://api.example.com/items"
        draft.headers = [.init("X-Note", "it's")]
        draft.body = .init(kind: .json, text: #"{"a":1}"#)
        let curl = RequestCode.curl(try prepared(draft), draft: draft)
        #expect(curl.contains("-X POST"))
        #expect(curl.contains(#"-H 'X-Note: it'\''s'"#))
        #expect(curl.contains(#"--data-raw '{"a":1}'"#))
        #expect(curl.contains("-L"))
        let back = try RequestCode.fromCurl(curl)
        #expect(back.method == "POST" && back.url == draft.url && back.body.text == draft.body.text)
        #expect(back.headers.contains { $0.name == "X-Note" && $0.value == "it's" })
    }

    @Test func writesDartForHttpAndDio() throws {
        var draft = RequestDraft()
        draft.method = "PATCH"
        draft.url = "https://api.example.com/items/1"
        draft.body = .init(kind: .json, text: #"{"price": "$5"}"#)
        draft.followRedirects = false
        let request = try prepared(draft)

        let http = RequestCode.dart(request, draft: draft, client: .http)
        #expect(http.hasPrefix("import 'package:http/http.dart' as http;"))
        #expect(http.contains("http.Request('PATCH', Uri.parse('https://api.example.com/items/1'));"))
        #expect(http.contains("'Content-Type': 'application/json',"))
        #expect(http.contains(#"request.body = '{"price": "\$5"}';"#))

        let dio = RequestCode.dart(request, draft: draft, client: .dio)
        #expect(dio.hasPrefix("import 'package:dio/dio.dart';"))
        #expect(dio.contains("method: 'PATCH',"))
        #expect(dio.contains("followRedirects: false,"))
        #expect(dio.contains("validateStatus: (_) => true,"))

        #expect(RequestCode.dartString("it's") == "\"it's\"")
        #expect(RequestCode.dartString("a\nb") == "'''a\nb'''")
        #expect(RequestCode.dartString("'\"") == #"'\'"'"#)
    }
}

@Suite struct RequestSecretsTests {
    @Test func secretsStayOffTheDisk() throws {
        var draft = RequestDraft()
        draft.url = "https://api.example.com"
        draft.auth.kind = .bearer
        draft.auth.token = "token-1"
        draft.auth.password = "pw-1"
        draft.headers = [.init("Cookie", "sid=1"), .init("X-Trace", "keep")]
        let clean = draft.withoutSecrets
        #expect(clean.auth.token.isEmpty && clean.auth.password.isEmpty)
        #expect(clean.headers.first { $0.name == "Cookie" }?.value == "")
        #expect(clean.headers.first { $0.name == "X-Trace" }?.value == "keep")

        draft.auth = .init(kind: .apiKey, keyName: "api_key", keyValue: "k-1", inQuery: true)
        draft.params = [.init("api_key", "k-1"), .init("page", "1")]
        #expect(draft.withoutSecrets.params.map(\.value) == ["", "1"])

        var preferences = ToolboxPreferences()
        preferences.request = draft
        preferences.history = (0..<120).map { _ in RequestHistoryEntry(draft: draft, status: 200, duration: 0.1, date: Date()) }
        preferences.saved = [draft]
        preferences.variables = [.init("token", "secret-value", secret: true), .init("base", "https://x.example")]
        let disk = preferences.forDisk
        #expect(disk.history.count == ToolboxPreferences.historyLimit)
        let written = String(data: try JSONEncoder().encode(disk), encoding: .utf8) ?? ""
        for secret in ["k-1", "secret-value"] { #expect(!written.contains(secret), "\(secret)") }
        #expect(written.contains("x.example"))
    }

    @Test func bigJSONIsNotKept() {
        var preferences = ToolboxPreferences()
        preferences.dartInput = String(repeating: "x", count: ToolboxPreferences.inputLimit + 1)
        #expect(preferences.forDisk.dartInput.isEmpty)
        preferences.dartInput = "{}"
        #expect(preferences.forDisk.dartInput == "{}")
    }

    @Test func preferencesFromAnOlderFileKeepTheirDefaults() throws {
        let preferences = try JSONDecoder().decode(ToolboxPreferences.self, from: Data(#"{"device": "pixel-8", "tool": "nonsense"}"#.utf8))
        #expect(preferences.device == "pixel-8")
        #expect(preferences.tool == .jsonToDart)
        #expect(preferences.history.isEmpty)
        let field = try JSONDecoder().decode(RequestDraft.Field.self, from: Data(#"{"name": "a"}"#.utf8))
        #expect(field.enabled && field.value.isEmpty && !field.secret)
    }

    @Test func responsesSayWhatTheyAre() {
        var response = RequestResponse(status: 200, headers: [("Content-Type", "application/json; charset=utf-8")], body: Data("{}".utf8),
                                       duration: 0.1, url: nil, redirects: [], timing: .init(), cookies: [], sentHeaders: [])
        #expect(response.statusText == "OK")
        #expect(response.isJSON && !response.isHTML && !response.isImage)
        #expect(response.header("content-type") == "application/json; charset=utf-8")
        response.headers = []
        response.body = Data("  [1]".utf8)
        #expect(response.isJSON)
        response.status = 418
        #expect(response.statusText == "I'm a Teapot")
        #expect(RequestRunner.explain(URLError(.cannotConnectToHost)).contains("refused"))
        #expect(RequestRunner.explain(URLError(.timedOut)).contains("in time"))
    }
}
