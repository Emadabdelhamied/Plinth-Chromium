import Foundation

/// A small client for the Dart VM service protocol (JSON-RPC 2.0 over a WebSocket), enough to ask
/// `flutter run` for a hot reload: it lists the services registered on the VM (flutter_tools registers
/// `reloadSources`, DWDS `hotRestart`) and calls them. Loopback addresses only.
@MainActor
final class FlutterVMService {
    struct CallError: Error, CustomStringConvertible {
        var description: String
    }

    let address: URL
    /// Service name (`reloadSources`, `hotRestart`) to the method that reaches it (`s2.reloadSources`).
    private(set) var services: [String: String] = [:]
    /// Events from streams listened to, with the stream's name.
    var onEvent: ((String, [String: Any]) -> Void)?
    /// The connection went away (flutter run ended, or the app was stopped).
    var onClose: (() -> Void)?

    private let session = URLSession(configuration: .ephemeral)
    private var task: URLSessionWebSocketTask?
    private var nextID = 1
    private var pending: [String: CheckedContinuation<[String: Any], Error>] = [:]
    private var closed = false

    init(address: URL) { self.address = address }

    /// Opens the connection and listens for registered services and isolate events.
    func connect() async throws {
        guard let host = address.host, host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "[::1]" else {
            throw CallError(description: "Only a VM service on this Mac can be used.")
        }
        let task = session.webSocketTask(with: address)
        task.maximumMessageSize = 16 << 20
        self.task = task
        task.resume()
        receive()
        _ = try await call("streamListen", ["streamId": "Service"], timeout: 8)
        _ = try? await call("streamListen", ["streamId": "Isolate"], timeout: 8)
    }

    /// The first isolate (a Flutter web app has one), or nil while no page is connected to flutter run.
    func mainIsolateID() async throws -> String? {
        let vm = try await call("getVM", [:], timeout: 8)
        let isolates = vm["isolates"] as? [[String: Any]] ?? []
        return isolates.first?["id"] as? String
    }

    func call(_ method: String, _ params: [String: Any], timeout: TimeInterval) async throws -> [String: Any] {
        guard let task, !closed else { throw CallError(description: "Not connected to flutter.") }
        let id = String(nextID)
        nextID += 1
        let message: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
        let data = try JSONSerialization.data(withJSONObject: message)
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            task.send(.string(String(decoding: data, as: UTF8.self))) { [weak self] error in
                guard let error else { return }
                Task { @MainActor in self?.finish(id, .failure(CallError(description: error.localizedDescription))) }
            }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(timeout))
                self?.finish(id, .failure(CallError(description: "flutter didn't answer in time.")))
            }
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
        for (id, _) in pending { finish(id, .failure(CallError(description: "Disconnected."))) }
        session.invalidateAndCancel()
    }

    private func finish(_ id: String, _ result: Result<[String: Any], Error>) {
        guard let continuation = pending.removeValue(forKey: id) else { return }
        continuation.resume(with: result)
    }

    private func receive() {
        task?.receive { [weak self] result in
            Task { @MainActor in
                guard let self, !self.closed else { return }
                switch result {
                case .success(let message):
                    switch message {
                    case .string(let text): self.handle(Data(text.utf8))
                    case .data(let data): self.handle(data)
                    @unknown default: break
                    }
                    self.receive()
                case .failure:
                    self.close()
                    self.onClose?()
                }
            }
        }
    }

    private func handle(_ data: Data) {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        if let id = (object["id"] as? String) ?? (object["id"] as? Int).map(String.init) {
            if let error = object["error"] as? [String: Any] {
                let message = error["message"] as? String ?? "The call failed."
                let detail = (error["data"] as? [String: Any])?["details"] as? String
                finish(id, .failure(CallError(description: detail.map { "\(message): \($0)" } ?? message)))
            } else {
                finish(id, .success(object["result"] as? [String: Any] ?? [:]))
            }
            return
        }
        guard object["method"] as? String == "streamNotify", let params = object["params"] as? [String: Any],
              let stream = params["streamId"] as? String, let event = params["event"] as? [String: Any] else { return }
        if stream == "Service", let service = event["service"] as? String {
            switch event["kind"] as? String {
            case "ServiceRegistered": services[service] = event["method"] as? String
            case "ServiceUnregistered": services[service] = nil
            default: break
            }
        }
        onEvent?(stream, event)
    }
}
