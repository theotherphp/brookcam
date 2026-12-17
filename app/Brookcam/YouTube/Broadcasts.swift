import Foundation

/// Broadcast housekeeping, ported from create-broadcast.sh, ensure-embed.sh,
/// cleanup-broadcasts.sh and check-embed.sh.
extension YouTubeAPI {
    // MARK: Titles

    /// "Brookcam - {date}" → "Brookcam - Wed Dec 17, 2026".
    static func title(from template: String, on date: Date = .now) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE MMM d, yyyy"
        return template.replacingOccurrences(of: "{date}", with: formatter.string(from: date))
    }

    /// The part of the title template before {date}: cleanup only touches
    /// broadcasts whose title starts with it, so anything made by hand in
    /// YouTube Studio is left alone.
    static func cleanupPrefix(for template: String) -> String {
        template.components(separatedBy: "{date}").first ?? template
    }

    // MARK: Create or reuse (create-broadcast.sh)

    struct Prepared: Sendable {
        var broadcast: Broadcast
        var reused: Bool
        /// Set when a broadcast stuck in "upcoming" was deleted first.
        var deletedStuck: String?
    }

    /// Makes sure there is a broadcast for ffmpeg to feed, before each start.
    func prepareBroadcast(title: String, privacy: String, streamID: String?) async throws -> Prepared {
        // If any broadcast is already active, reconnecting ffmpeg to the same
        // stream key is enough: a new broadcast would compete with the live
        // one and viewers would get "video unavailable".
        let active: Page<Broadcast> = try await get("liveBroadcasts", [
            "part": "snippet,status", "broadcastStatus": "active", "maxResults": "50",
        ])
        if let live = active.items?.first {
            return Prepared(broadcast: live, reused: true)
        }

        // One stuck in "upcoming" with today's title is deleted and recreated.
        var deletedStuck: String?
        let upcoming: Page<Broadcast> = try await get("liveBroadcasts", [
            "part": "snippet", "broadcastStatus": "upcoming", "maxResults": "50",
        ])
        if let stuck = upcoming.items?.first(where: { $0.snippet?.title == title }) {
            try await send("DELETE", "liveBroadcasts", ["id": stuck.id])
            deletedStuck = stuck.id
        }

        let streams = try await liveStreams()
        guard let stream = streams.first(where: { $0.id == streamID }) ?? streams.first else {
            throw APIError(status: 0, message: "this channel has no stream keys. Create one in YouTube Studio.")
        }

        // YouTube needs a start time in the future. Embedding isn't set here:
        // YouTube resets it when the broadcast goes live (see ensureEmbeddable).
        struct New: Encodable {
            struct Snippet: Encodable { var title: String; var scheduledStartTime: String }
            struct Details: Encodable { var enableAutoStart = true; var enableAutoStop = true; var enableDvr = false }
            struct Status: Encodable { var privacyStatus: String; var selfDeclaredMadeForKids = false }
            var snippet: Snippet
            var contentDetails = Details()
            var status: Status
        }
        let start = Date.now.addingTimeInterval(120).formatted(.iso8601)
        let created = try JSONDecoder().decode(Broadcast.self, from: try await send(
            "POST", "liveBroadcasts", ["part": "snippet,contentDetails,status"],
            body: New(snippet: .init(title: title, scheduledStartTime: start),
                      status: .init(privacyStatus: privacy))))

        try await send("POST", "liveBroadcasts/bind", [
            "id": created.id, "part": "id,contentDetails", "streamId": stream.id,
        ])
        return Prepared(broadcast: created, reused: false, deletedStuck: deletedStuck)
    }

    // MARK: Embedding (ensure-embed.sh)

    enum EmbedEvent: Sendable {
        case live(String)
        case turnedOn(String)
        case failed(String, String)
        case confirmed(String)
        case gaveUp
    }

    /// Waits for the broadcast to go live, then keeps the video embeddable
    /// until that has held for a minute. Run it alongside ffmpeg. With
    /// `fix` false it only reports going live.
    ///
    /// Why after go-live: YouTube resets embeddable to the channel default
    /// when a broadcast goes live (Dec 2026: the default became false), so
    /// setting it at creation doesn't stick. liveBroadcast
    /// contentDetails.enableEmbed can't be written; it mirrors the video's flag.
    func ensureEmbeddable(fix: Bool = true, report: @Sendable (EmbedEvent) async -> Void) async {
        let poll = Duration.seconds(15), timeout = Duration.seconds(900), stableNeeded = 4
        let clock = ContinuousClock(), deadline = clock.now + timeout
        var stable = 0
        var announced: String?

        while clock.now < deadline, !Task.isCancelled {
            if let id = try? await liveBroadcastID() {
                if id != announced {
                    await report(.live(id))
                    announced = id
                }
                if !fix { return }
                if let status = try? await videoStatus(id) {
                    if status.embeddable == true {
                        stable += 1
                        if stable >= stableNeeded {
                            await report(.confirmed(id))
                            return
                        }
                    } else {
                        stable = 0
                        do {
                            try await setEmbeddable(id, status)
                            await report(.turnedOn(id))
                        } catch {
                            await report(.failed(id, error.localizedDescription))
                        }
                    }
                }
            } else {
                stable = 0
            }
            try? await Task.sleep(for: poll)
        }
        if !Task.isCancelled { await report(.gaveUp) }
    }

    /// The broadcast that is actually live (not just "active"), if any.
    func liveBroadcastID() async throws -> String? {
        let page: Page<Broadcast> = try await get("liveBroadcasts", [
            "part": "id,status", "broadcastStatus": "active",
        ])
        return page.items?.first { $0.status?.lifeCycleStatus == "live" }?.id
    }

    private func videoStatus(_ id: String) async throws -> VideoStatus? {
        let page: Page<Video> = try await get("videos", ["part": "status", "id": id])
        return page.items?.first?.status
    }

    /// videos.update replaces the whole status part, so the current values
    /// are sent back with only embeddable changed.
    func setEmbeddable(_ id: String, _ status: VideoStatus) async throws {
        struct Update: Encodable { var id: String; var status: VideoStatus }
        var status = status
        status.embeddable = true
        try await send("PUT", "videos", ["part": "status"], body: Update(id: id, status: status))
    }

    /// Reads the status again first, then turns embedding on.
    func setEmbeddable(_ id: String) async throws {
        guard let status = try await videoStatus(id) else {
            throw APIError(status: 404, message: "the live video wasn't found")
        }
        try await setEmbeddable(id, status)
    }

    // MARK: Watchdog

    struct WatchdogStatus: Sendable {
        var liveBroadcastID: String?
        /// liveStreams healthStatus: good, ok, bad or noData.
        var streamHealth: String?
        var embeddable: Bool?
        var viewers: Int?
    }

    /// What the watchdog asks YouTube each check (about 3 quota units).
    func watchdogStatus(streamID: String?) async throws -> WatchdogStatus {
        var result = WatchdogStatus()
        result.liveBroadcastID = try await liveBroadcastID()
        let streams = try await liveStreams()
        let stream = streams.first { $0.id == streamID } ?? streams.first
        result.streamHealth = stream?.status?.healthStatus?.status
        if let id = result.liveBroadcastID {
            let page: Page<Video> = try await get("videos", ["part": "status,liveStreamingDetails", "id": id])
            let video = page.items?.first
            result.embeddable = video?.status?.embeddable
            result.viewers = video?.liveStreamingDetails?.concurrentViewers.flatMap(Int.init)
        }
        return result
    }

    // MARK: Cleanup (cleanup-broadcasts.sh)

    struct Cleanup: Sendable {
        var due: [Broadcast]
        var deleted: [Broadcast] = []
        var failures: [String] = []
        var left: Int { due.count - deleted.count - failures.count }
    }

    /// Deletes finished broadcasts (and their videos) whose title starts with
    /// `prefix` and that ended more than `keepDays` ago. Finished broadcasts
    /// stay on the channel as public videos, so without this anyone could
    /// scroll back through old footage. Each delete costs 50 of the 10,000
    /// daily quota units, so at most 30 go per run; the rest wait.
    func cleanUp(prefix: String, keepDays: Int, dryRun: Bool) async throws -> Cleanup {
        let cutoff = Date.now.addingTimeInterval(-Double(keepDays) * 86_400)
        var due: [Broadcast] = []
        var pageToken: String?
        repeat {
            var query = ["part": "id,snippet", "broadcastStatus": "completed", "maxResults": "50"]
            if let pageToken { query["pageToken"] = pageToken }
            let page: Page<Broadcast> = try await get("liveBroadcasts", query)
            due += (page.items ?? []).filter { b in
                guard b.title.hasPrefix(prefix), !prefix.isEmpty,
                      let ended = Self.date(b.snippet?.actualEndTime ?? b.snippet?.scheduledStartTime) else { return false }
                return ended < cutoff
            }
            pageToken = page.nextPageToken
        } while pageToken != nil

        var result = Cleanup(due: due)
        guard !dryRun else { return result }
        for broadcast in due.prefix(30) {
            do {
                try await send("DELETE", "liveBroadcasts", ["id": broadcast.id])
                result.deleted.append(broadcast)
            } catch {
                result.failures.append("\(broadcast.title): \(error.localizedDescription)")
            }
        }
        return result
    }

    // MARK: Recent broadcasts (check-embed.sh)

    struct Recent: Sendable, Identifiable {
        var broadcast: Broadcast
        var video: Video?
        var id: String { broadcast.id }

        var embeddable: Bool? { video?.status?.embeddable }
        var madeForKids: Bool? { video?.status?.madeForKids }
        var ageRestricted: Bool { video?.contentDetails?.contentRating?.ytRating == "ytAgeRestricted" }
        var started: Date? {
            YouTubeAPI.date(broadcast.snippet?.actualStartTime ?? broadcast.snippet?.scheduledStartTime)
        }
    }

    /// Read-only: the latest broadcasts with their embedding-related settings.
    func recentBroadcasts(count: Int = 15) async throws -> [Recent] {
        let page: Page<Broadcast> = try await get("liveBroadcasts", [
            "part": "id,snippet,status,contentDetails", "broadcastStatus": "all",
            "broadcastType": "all", "maxResults": String(count),
        ])
        let broadcasts = page.items ?? []
        guard !broadcasts.isEmpty else { return [] }
        let videos: Page<Video> = try await get("videos", [
            "part": "status,contentDetails", "id": broadcasts.map(\.id).joined(separator: ","),
        ])
        let byID = Dictionary((videos.items ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return broadcasts.map { Recent(broadcast: $0, video: byID[$0.id]) }
    }

    /// YouTube's timestamps: ISO 8601 UTC, with or without fractional seconds.
    static func date(_ string: String?) -> Date? {
        guard let string else { return nil }
        return (try? Date(string, strategy: .iso8601))
            ?? (try? Date(string, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
    }
}
