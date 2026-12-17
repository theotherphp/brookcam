import Foundation
import Network

/// Quick reachability checks used before each stream start (run.sh's
/// wait_for_network) and for the Internet tile.
nonisolated enum NetworkCheck {
    /// True when Google's APIs answer, the same check as run.sh.
    static func google() async -> Bool {
        var request = URLRequest(url: URL(string: "https://www.googleapis.com/generate_204")!,
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3)
        request.httpMethod = "GET"
        guard let (_, response) = try? await URLSession.shared.data(for: request) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 204
    }

    /// True when something accepts a TCP connection at host:port within
    /// `timeout`. Run from Brookcam, this uses Brookcam's Local Network
    /// permission (run.sh needed the Apple-signed nc for that).
    static func tcp(host: String, port: UInt16, timeout: Duration = .seconds(3)) async -> Bool {
        guard !host.isEmpty, let nwPort = NWEndpoint.Port(rawValue: port) else { return false }
        let queue = DispatchQueue(label: "com.brookcam.Brookcam.tcp-check")
        // Only touched on `queue`.
        final class Once: @unchecked Sendable { var done = false }
        let once = Once()
        return await withCheckedContinuation { cont in
            let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
            let finish: @Sendable (Bool) -> Void = { ok in
                guard !once.done else { return }
                once.done = true
                connection.cancel()
                cont.resume(returning: ok)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(true)
                // .waiting means no route right now (or Local Network denied).
                case .failed, .waiting: finish(false)
                default: break
                }
            }
            connection.start(queue: queue)
            let seconds = Double(timeout.components.seconds)
            queue.asyncAfter(deadline: .now() + seconds) { finish(false) }
        }
    }
}
