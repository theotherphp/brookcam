import Foundation
import Network

/// A one-shot HTTP listener on 127.0.0.1 that catches Google's sign-in
/// redirect (http://127.0.0.1:<port>/?code=…&state=…), replacing the
/// copy-and-paste step of setup-oauth.sh. Loopback traffic does not need the
/// Local Network permission.
nonisolated final class LoopbackServer: @unchecked Sendable {
    enum Failure: Error { case cancelled, timedOut, couldNotListen }

    let port: UInt16
    private let listener: NWListener
    private let queue: DispatchQueue
    // Guarded by `queue`.
    private var result: Result<[String: String], Error>?
    private var waiter: CheckedContinuation<[String: String], Error>?

    private init(listener: NWListener, queue: DispatchQueue, port: UInt16) {
        self.listener = listener
        self.queue = queue
        self.port = port
    }

    static func start() async throws -> LoopbackServer {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "com.brookcam.Brookcam.oauth-loopback")

        // Only touched on `queue`, where the state handler runs.
        final class Once: @unchecked Sendable { var done = false }
        let once = Once()
        let port: UInt16 = try await withCheckedThrowingContinuation { cont in
            listener.stateUpdateHandler = { state in
                guard !once.done else { return }
                switch state {
                case .ready:
                    once.done = true
                    cont.resume(returning: listener.port?.rawValue ?? 0)
                case .failed, .cancelled:
                    once.done = true
                    cont.resume(throwing: Failure.couldNotListen)
                default:
                    break
                }
            }
            listener.newConnectionHandler = { $0.cancel() }
            listener.start(queue: queue)
        }
        guard port != 0 else { listener.cancel(); throw Failure.couldNotListen }

        let server = LoopbackServer(listener: listener, queue: queue, port: port)
        listener.stateUpdateHandler = nil
        listener.newConnectionHandler = { [weak server] in server?.handle($0) }
        return server
    }

    /// The redirect's query parameters (code and state, or error).
    func waitForRedirect(timeout: Duration) async throws -> [String: String] {
        let timer = Task { [weak self] in
            try await Task.sleep(for: timeout)
            self?.stop(with: Failure.timedOut)
        }
        defer { timer.cancel() }
        return try await withCheckedThrowingContinuation { cont in
            queue.async {
                if let result = self.result { cont.resume(with: result) } else { self.waiter = cont }
            }
        }
    }

    func stop(with error: Error = Failure.cancelled) {
        queue.async { self.finish(.failure(error)) }
    }

    // MARK: On `queue`

    private func finish(_ outcome: Result<[String: String], Error>) {
        guard result == nil else { return }
        result = outcome
        listener.cancel()
        waiter?.resume(with: outcome)
        waiter = nil
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
            let request = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
            let words = request.split(separator: "\r\n").first?.split(separator: " ") ?? []
            guard words.count >= 2, words[0] == "GET",
                  let url = URLComponents(string: String(words[1])), url.path == "/",
                  let items = url.queryItems,
                  items.contains(where: { $0.name == "code" || $0.name == "error" }) else {
                // Browsers also ask for /favicon.ico; that's not the redirect.
                self.respond(connection, status: "404 Not Found", body: "Not found")
                return
            }
            var query: [String: String] = [:]
            for item in items { query[item.name] = item.value ?? "" }
            let ok = query["code"] != nil
            self.respond(connection, status: "200 OK", body: ok
                ? "Brookcam is signed in to YouTube. You can close this tab and go back to Brookcam."
                : "Sign-in was not completed. You can close this tab and try again in Brookcam.")
            self.finish(.success(query))
        }
    }

    private func respond(_ connection: NWConnection, status: String, body: String) {
        let html = """
            <!doctype html><meta charset="utf-8"><title>Brookcam</title>
            <body style="font: 17px -apple-system, sans-serif; margin: 15vh auto; max-width: 32em; text-align: center">
            <p>\(body)</p></body>
            """
        let bytes = Data(html.utf8)
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\n"
            + "Content-Length: \(bytes.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + bytes, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
