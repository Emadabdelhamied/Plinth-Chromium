import Foundation

/// The OpenAI chat API as local model servers speak it (Ollama, llama.cpp's llama-server, LM Studio):
/// `GET <server>/models` lists the models, `POST <server>/chat/completions` answers, streamed as
/// server-sent events. Pure, so it can be tested without a server.
enum OpenAIChat {
    /// The server's API address from what the person typed: http or https, with "/v1" added when
    /// there is no path (Ollama and LM Studio serve the API there). Nil when it isn't a web address.
    static func serverURL(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host(), !host.isEmpty else { return nil }
        let path = url.path()
        return path.isEmpty || path == "/" ? url.appending(path: "v1") : url
    }

    /// Only a server on this Mac is used, so page text never leaves it.
    static func isOnThisMac(_ url: URL) -> Bool {
        guard let host = url.host()?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")) else { return false }
        return host == "localhost" || host.hasSuffix(".localhost") || host == "::1" || host.hasPrefix("127.")
    }

    /// "localhost:11434", for messages.
    static func shortAddress(_ url: URL) -> String {
        let host = url.host() ?? url.absoluteString
        return url.port.map { "\(host):\($0)" } ?? host
    }

    /// The model names in a `/models` response, or nil when it isn't one.
    static func modelIDs(fromModelsResponse data: Data) -> [String]? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = object["data"] as? [[String: Any]] else { return nil }
        return list.compactMap { $0["id"] as? String }
    }

    /// The model to use: the chosen one if the server has it (Ollama names "qwen2.5" "qwen2.5:latest"),
    /// or with nothing chosen, the first one the server lists.
    static func chooseModel(preferred: String, offered: [String]) -> String? {
        let wanted = preferred.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else { return offered.first }
        if offered.contains(wanted) { return wanted }
        return offered.first { $0.lowercased() == wanted.lowercased() || $0.lowercased() == wanted.lowercased() + ":latest" }
    }

    /// The body of a chat request: the instructions as the system message and the prompt as the user's.
    static func chatBody(model: String, instructions: String, prompt: String, stream: Bool) -> Data {
        let body: [String: Any] = [
            "model": model,
            "stream": stream,
            "temperature": 0.3,
            "messages": [
                ["role": "system", "content": instructions],
                ["role": "user", "content": prompt],
            ],
        ]
        return (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
    }

    enum StreamEvent: Equatable {
        /// More of the answer.
        case text(String)
        /// The answer is complete.
        case done
        /// The server reported a problem mid-answer.
        case error(String)
        /// Anything else: comments, keep-alives, a role-only first chunk.
        case skip
    }

    /// One line of a streamed answer ("data: {…}").
    static func event(fromLine line: String) -> StreamEvent {
        guard line.hasPrefix("data:") else { return .skip }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" { return .done }
        guard let data = payload.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .skip }
        if let message = errorMessage(in: object) { return .error(message) }
        guard let choices = object["choices"] as? [[String: Any]], let first = choices.first,
              let delta = first["delta"] as? [String: Any], let content = delta["content"] as? String,
              !content.isEmpty else { return .skip }
        return .text(content)
    }

    /// The answer in a response that wasn't streamed (a server that ignores "stream").
    static func messageContent(fromResponse data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = object["choices"] as? [[String: Any]], let first = choices.first,
              let message = first["message"] as? [String: Any] else { return nil }
        return message["content"] as? String
    }

    /// The server's own words for an error response ({"error": {"message": …}} or {"error": "…"}).
    static func errorMessage(fromResponse data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return errorMessage(in: object)
    }

    private static func errorMessage(in object: [String: Any]) -> String? {
        if let error = object["error"] as? [String: Any] { return error["message"] as? String ?? "The local model reported an error." }
        if let error = object["error"] as? String { return error }
        return nil
    }

    /// The part of the answer to show. A reasoning model's "<think>…</think>" is left out, and
    /// nothing shows while it is still thinking.
    static func visibleAnswer(_ raw: String) -> String {
        var text = raw
        while let open = text.range(of: "<think>") {
            if let close = text.range(of: "</think>", range: open.upperBound..<text.endIndex) {
                text.removeSubrange(open.lowerBound..<close.upperBound)
            } else {
                text.removeSubrange(open.lowerBound..<text.endIndex)
            }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
