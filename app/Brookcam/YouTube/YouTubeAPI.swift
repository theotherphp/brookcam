import Foundation

/// The YouTube Data API v3 calls Brookcam makes (yt_get / yt_send in lib.sh).
nonisolated struct YouTubeAPI: Sendable {
    let token: @Sendable () async throws -> String

    init(auth: GoogleAuth) {
        token = { try await auth.token() }
    }

    private static let base = "https://www.googleapis.com/youtube/v3/"

    struct APIError: LocalizedError {
        var status: Int
        var message: String
        var reason: String?
        var errorDescription: String? { "YouTube said: \(message)" }
    }

    func get<T: Decodable>(_ resource: String, _ query: [String: String], as: T.Type = T.self) async throws -> T {
        let data = try await call("GET", resource, query)
        return try JSONDecoder().decode(T.self, from: data)
    }

    /// POST, PUT or DELETE. A successful DELETE returns an empty body.
    @discardableResult
    func send(_ method: String, _ resource: String, _ query: [String: String], body: (some Encodable)? = Optional<Never>.none) async throws -> Data {
        try await call(method, resource, query, body: try body.map { try JSONEncoder().encode($0) })
    }

    private func call(_ method: String, _ resource: String, _ query: [String: String], body: Data? = nil) async throws -> Data {
        var url = URLComponents(string: Self.base + resource)!
        url.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        var request = URLRequest(url: url.url!, timeoutInterval: 30)
        request.httpMethod = method
        request.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response): (Data, URLResponse)
        do { (data, response) = try await URLSession.shared.data(for: request) } catch {
            throw GoogleAuthError.network(error.localizedDescription)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            struct Wrapper: Decodable {
                struct Body: Decodable {
                    var message: String?
                    var errors: [Item]?
                }
                struct Item: Decodable { var reason: String? }
                var error: Body?
            }
            let error = (try? JSONDecoder().decode(Wrapper.self, from: data))?.error
            throw APIError(status: status,
                           message: error?.message ?? "HTTP \(status)",
                           reason: error?.errors?.first?.reason)
        }
        return data
    }
}

// MARK: - Resources

nonisolated struct Page<Item: Decodable & Sendable>: Decodable, Sendable {
    var items: [Item]?
    var nextPageToken: String?
}

nonisolated struct Channel: Decodable, Sendable {
    var id: String
    var snippet: Snippet?
    struct Snippet: Decodable, Sendable { var title: String? }
}

nonisolated struct LiveStream: Decodable, Sendable, Identifiable {
    var id: String
    var snippet: Snippet?
    var cdn: CDN?
    var status: Status?

    struct Snippet: Decodable, Sendable { var title: String? }
    struct CDN: Decodable, Sendable {
        var ingestionInfo: Ingestion?
        struct Ingestion: Decodable, Sendable { var streamName: String? }
    }
    struct Status: Decodable, Sendable {
        var streamStatus: String?
        var healthStatus: Health?
        struct Health: Decodable, Sendable { var status: String? }
    }

    var key: String? { cdn?.ingestionInfo?.streamName }
}

nonisolated struct Broadcast: Decodable, Sendable, Identifiable {
    var id: String
    var snippet: Snippet?
    var status: Status?
    var contentDetails: Details?

    struct Snippet: Decodable, Sendable {
        var title: String?
        var scheduledStartTime: String?
        var actualStartTime: String?
        var actualEndTime: String?
    }
    struct Status: Decodable, Sendable {
        var lifeCycleStatus: String?
        var privacyStatus: String?
    }
    struct Details: Decodable, Sendable {
        var enableEmbed: Bool?
        var boundStreamId: String?
    }

    var title: String { snippet?.title ?? id }
}

nonisolated struct Video: Decodable, Sendable {
    var id: String
    var status: VideoStatus?
    var contentDetails: Details?
    var liveStreamingDetails: LiveDetails?
    struct LiveDetails: Decodable, Sendable { var concurrentViewers: String? }
    struct Details: Decodable, Sendable {
        var contentRating: Rating?
        struct Rating: Decodable, Sendable { var ytRating: String? }
    }
}

/// The writable part of a video's status. videos.update replaces the whole
/// status part, so it is read, changed and sent back whole.
nonisolated struct VideoStatus: Codable, Sendable {
    var privacyStatus: String?
    var embeddable: Bool?
    var license: String?
    var publicStatsViewable: Bool?
    var selfDeclaredMadeForKids: Bool?
    /// Read-only; not sent back.
    var madeForKids: Bool?

    enum CodingKeys: String, CodingKey {
        case privacyStatus, embeddable, license, publicStatsViewable, selfDeclaredMadeForKids, madeForKids
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(privacyStatus, forKey: .privacyStatus)
        try c.encodeIfPresent(embeddable, forKey: .embeddable)
        try c.encodeIfPresent(license, forKey: .license)
        try c.encodeIfPresent(publicStatsViewable, forKey: .publicStatsViewable)
        try c.encode(selfDeclaredMadeForKids ?? false, forKey: .selfDeclaredMadeForKids)
    }
}

// MARK: - Account

extension YouTubeAPI {
    func myChannelTitle() async throws -> String {
        try await myChannel()?.snippet?.title ?? "YouTube"
    }

    func myChannel() async throws -> Channel? {
        let page: Page<Channel> = try await get("channels", ["part": "snippet", "mine": "true"])
        return page.items?.first
    }

    /// The channel's reusable streams (each has a stream key).
    func liveStreams() async throws -> [LiveStream] {
        let page: Page<LiveStream> = try await get("liveStreams", [
            "part": "id,snippet,cdn,status", "mine": "true", "maxResults": "50",
        ])
        return page.items ?? []
    }
}
