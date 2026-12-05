import Foundation

/// What came back from a request.
struct RequestResponse: Sendable {
    struct Timing: Sendable {
        var dns: Double?
        var connect: Double?
        var tls: Double?
        var waiting: Double?
        var download: Double?
    }

    var status: Int
    var headers: [(name: String, value: String)]
    var body: Data
    var duration: Double
    var url: URL?
    var redirects: [String]
    var timing: Timing
    var cookies: [HTTPCookie]
    /// The request as it went out, headers included (for the Request headers view).
    var sentHeaders: [(name: String, value: String)]

    var statusText: String { Self.reasons[status] ?? HTTPURLResponse.localizedString(forStatusCode: status).capitalized }

    /// The usual reason phrases (Foundation's own say "no error" for 200).
    static let reasons: [Int: String] = [
        100: "Continue", 101: "Switching Protocols", 200: "OK", 201: "Created", 202: "Accepted", 203: "Non-Authoritative Information",
        204: "No Content", 205: "Reset Content", 206: "Partial Content", 301: "Moved Permanently", 302: "Found", 303: "See Other",
        304: "Not Modified", 307: "Temporary Redirect", 308: "Permanent Redirect", 400: "Bad Request", 401: "Unauthorized",
        402: "Payment Required", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed", 406: "Not Acceptable",
        408: "Request Timeout", 409: "Conflict", 410: "Gone", 411: "Length Required", 412: "Precondition Failed",
        413: "Content Too Large", 415: "Unsupported Media Type", 418: "I'm a Teapot", 422: "Unprocessable Content",
        425: "Too Early", 426: "Upgrade Required", 428: "Precondition Required", 429: "Too Many Requests",
        431: "Request Header Fields Too Large", 451: "Unavailable For Legal Reasons", 500: "Internal Server Error",
        501: "Not Implemented", 502: "Bad Gateway", 503: "Service Unavailable", 504: "Gateway Timeout",
        505: "HTTP Version Not Supported",
    ]

    func header(_ name: String) -> String? { headers.first { $0.name.lowercased() == name.lowercased() }?.value }

    var contentType: String { (header("Content-Type") ?? "").lowercased() }

    var isJSON: Bool {
        if contentType.contains("json") { return true }
        let start = body.prefix(64).first { !(" \n\r\t".utf8.contains($0)) }
        return contentType.isEmpty && (start == UInt8(ascii: "{") || start == UInt8(ascii: "["))
    }

    var isImage: Bool { contentType.hasPrefix("image/") }
    var isHTML: Bool { contentType.contains("html") }
    var isXML: Bool { contentType.contains("xml") }

    var text: String? {
        if let s = String(data: body, encoding: .utf8) { return s }
        if contentType.contains("charset=iso-8859-1") || contentType.contains("charset=latin1") { return String(data: body, encoding: .isoLatin1) }
        return nil
    }
}

/// Sends the Request tool's requests. Its own session, ephemeral: cookies live until Lintel quits, never in the
/// browser's profile, and nothing is cached.
final class RequestRunner: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .always
        configuration.httpShouldSetCookies = true
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.urlCache = nil
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    private let lock = NSLock()
    private var states: [Int: TaskState] = [:]

    private struct TaskState {
        var follow: Bool
        var trustLocal: Bool
        var redirects: [String] = []
        var metrics: URLSessionTaskMetrics?
    }

    func clearCookies() {
        session.configuration.httpCookieStorage?.removeCookies(since: .distantPast)
    }

    var cookieCount: Int { session.configuration.httpCookieStorage?.cookies?.count ?? 0 }

    func send(_ prepared: PreparedRequest) async throws -> RequestResponse {
        let start = Date()
        let task = session.dataTask(with: prepared.request)
        lock.withLock { states[task.taskIdentifier] = TaskState(follow: prepared.followRedirects, trustLocal: prepared.trustLocalCertificates) }
        defer { _ = lock.withLock { states.removeValue(forKey: task.taskIdentifier) } }
        let (data, response): (Data, URLResponse) = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let delegate = Collector(continuation: continuation)
                task.delegate = delegate
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
        let duration = Date().timeIntervalSince(start)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        let state = lock.withLock { states[task.taskIdentifier] }
        var headers: [(String, String)] = []
        for (key, value) in http.allHeaderFields {
            headers.append((String(describing: key), String(describing: value)))
        }
        headers.sort { $0.0.lowercased() < $1.0.lowercased() }
        let cookies = http.url.map { HTTPCookie.cookies(withResponseHeaderFields: http.allHeaderFields as? [String: String] ?? [:], for: $0) } ?? []
        let sent = (task.currentRequest?.allHTTPHeaderFields ?? prepared.request.allHTTPHeaderFields ?? [:])
            .map { ($0.key, $0.value) }.sorted { $0.0.lowercased() < $1.0.lowercased() }
        return RequestResponse(status: http.statusCode, headers: headers, body: data,
                               duration: state?.metrics?.taskInterval.duration ?? duration, url: http.url,
                               redirects: state?.redirects ?? [], timing: timing(state?.metrics), cookies: cookies, sentHeaders: sent)
    }

    private func timing(_ metrics: URLSessionTaskMetrics?) -> RequestResponse.Timing {
        guard let t = metrics?.transactionMetrics.last else { return .init() }
        func span(_ a: Date?, _ b: Date?) -> Double? { if let a, let b { b.timeIntervalSince(a) } else { nil } }
        return .init(dns: span(t.domainLookupStartDate, t.domainLookupEndDate),
                     connect: span(t.connectStartDate, t.secureConnectionStartDate ?? t.connectEndDate),
                     tls: span(t.secureConnectionStartDate, t.secureConnectionEndDate),
                     waiting: span(t.requestStartDate, t.responseStartDate),
                     download: span(t.responseStartDate, t.responseEndDate))
    }

    // MARK: Session delegate

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        let follow = lock.withLock { () -> Bool in
            guard var state = states[task.taskIdentifier] else { return true }
            if state.follow, let url = request.url { state.redirects.append("\(response.statusCode) → \(url.absoluteString)") }
            states[task.taskIdentifier] = state
            return state.follow
        }
        completionHandler(follow ? request : nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        lock.withLock { states[task.taskIdentifier]?.metrics = metrics }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let trustLocal = lock.withLock { states[task.taskIdentifier]?.trustLocal ?? false }
        // Only for servers on this Mac or the local network, and only when asked: a dev server's own certificate.
        if trustLocal, challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           PreparedRequest.isLocal(host: challenge.protectionSpace.host), let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
            return
        }
        completionHandler(.performDefaultHandling, nil)
    }

    /// Gathers one task's data and response for an async caller.
    private final class Collector: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        var continuation: CheckedContinuation<(Data, URLResponse), Error>?
        var data = Data()
        var response: URLResponse?

        init(continuation: CheckedContinuation<(Data, URLResponse), Error>) { self.continuation = continuation }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            self.response = response
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            self.data.append(data)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error { continuation?.resume(throwing: error) }
            else if let response { continuation?.resume(returning: (data, response)) }
            else if let fallback = task.response { continuation?.resume(returning: (data, fallback)) }
            else { continuation?.resume(throwing: URLError(.badServerResponse)) }
            continuation = nil
        }
    }

    /// A short, plain explanation of why a request failed.
    static func explain(_ error: Error) -> String {
        guard let e = error as? URLError else { return error.localizedDescription }
        switch e.code {
        case .cancelled: return "Stopped."
        case .timedOut: return "The server didn't answer in time."
        case .cannotFindHost, .dnsLookupFailed: return "Lintel couldn't find this server. Check the address."
        case .cannotConnectToHost: return "The server refused the connection. Is it running?"
        case .notConnectedToInternet: return "This Mac is offline."
        case .networkConnectionLost: return "The connection dropped."
        case .serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateHasBadDate, .serverCertificateNotYetValid:
            return "The server's certificate isn't trusted. For a server on this Mac or your network, turn on “Trust self-signed certificates”."
        case .secureConnectionFailed:
            return "The secure connection failed. For a server on this Mac or your network with its own certificate, "
                + "turn on “Trust self-signed certificates”."
        case .appTransportSecurityRequiresSecureConnection: return "macOS blocked this plain-http request."
        default: return e.localizedDescription
        }
    }
}
