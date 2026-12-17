import Foundation

/// One watchdog check, for the bar of recent checks in the main window.
struct WatchdogCheck: Identifiable {
    let id = UUID()
    let time: Date
    let health: Health
    let summary: String
}

/// Settings › Watchdog, read fresh at every check.
private struct WatchdogSettings {
    let defaults = UserDefaults.standard
    func bool(_ key: String) -> Bool { defaults.object(forKey: key) == nil ? true : defaults.bool(forKey: key) }
    /// integer(forKey:) also reads numbers given as text, as from launch arguments.
    func int(_ key: String, _ fallback: Int) -> Int { defaults.object(forKey: key) == nil ? fallback : defaults.integer(forKey: key) }

    var enabled: Bool { bool("watchdogEnabled") }
    var minutes: Int { max(1, int("watchdogMinutes", 5)) }
    var downWhenNotLive: Bool { bool("downWhenNotLive") }
    var downWhenNoData: Bool { bool("downWhenNoData") }
    var downWhenEmbedOff: Bool { bool("downWhenEmbedOff") }
    var keepEmbedding: Bool { bool("keepEmbedding") }
    var restartWhenDown: Bool { bool("restartWhenDown") }
    var alertAfter: Int { max(1, int("alertAfter", 3)) }
    var notifyRecovered: Bool { bool("notifyRecovered") }
    var notifyMacRestart: Bool { defaults.bool(forKey: "notifyMacRestart") }
    var notifySignIn: Bool { bool("notifySignIn") }
}

extension AppModel {
    /// Everything that runs for as long as Brookcam is open, whether or not
    /// the main window is.
    func launch() async {
        guard backgroundTasks.isEmpty else { return }
        backgroundTasks = [
            Task { await monitorCamera() },
            Task { await runWatchdog() },
        ]
        if WatchdogSettings().notifyMacRestart, ProcessInfo.processInfo.systemUptime < 600 {
            alert("The Mac restarted at \(Date.now.addingTimeInterval(-ProcessInfo.processInfo.systemUptime).formatted(date: .omitted, time: .shortened)). Brookcam has opened.")
        }
        await checkEncoder()
        await checkYouTube()
        if WatchdogSettings().bool("startStreamingOnOpen") {
            startStreaming()
        }
        #if DEBUG
        await selfTestYouTubeIfAsked()
        #endif
    }

    // MARK: - Watchdog (replaces watchdog.sh, with the YouTube API instead of yt-dlp)

    private func runWatchdog() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(WatchdogSettings().minutes * 60))
            guard WatchdogSettings().enabled, isRunning else {
                if !isRunning { watchdogFailures = 0 }
                continue
            }
            await watchdogCheck()
        }
    }

    func watchdogCheck() async {
        let settings = WatchdogSettings()

        guard case .sending(let since) = phase else {
            // The supervisor is already waiting or retrying; count it for alerts only.
            return failed("Not sending to YouTube: \(headline.lowercased())", restart: false)
        }
        if Date.now.timeIntervalSince(since) < 120 {
            return record(.idle, "Stream just started; skipped this check")
        }

        guard await checkInternet() else {
            return failed("No internet connection", restart: false)
        }

        let status: YouTubeAPI.WatchdogStatus
        do {
            status = try await youtube.watchdogStatus(streamID: UserDefaults.standard.string(forKey: "youtubeStreamID"))
        } catch GoogleAuthError.signInExpired {
            alertSignInExpired()
            updateYouTubeTile()
            return failed("YouTube sign-in stopped working", restart: false)
        } catch {
            return record(.idle, "Couldn't ask YouTube: \(error.localizedDescription)")
        }

        viewers = status.viewers
        var problems: [String] = []
        var notes: [String] = []
        if status.liveBroadcastID == nil, settings.downWhenNotLive {
            problems.append("YouTube doesn't show the stream as live")
        }
        switch status.streamHealth {
        case "noData" where settings.downWhenNoData: problems.append("YouTube gets no video from Brookcam")
        case "bad": notes.append("YouTube rates the stream health as bad")
        default: break
        }
        if let id = status.liveBroadcastID, status.embeddable == false {
            if settings.keepEmbedding {
                do {
                    try await youtube.setEmbeddable(id)
                    log(.degraded, "Embedding had been turned off; turned it back on")
                    notes.append("embedding was off and was turned back on")
                } catch {
                    if settings.downWhenEmbedOff { problems.append("embedding is off and couldn't be turned on") }
                }
            } else if settings.downWhenEmbedOff {
                problems.append("embedding is off")
            }
        }
        updateYouTubeTile(status, problems: problems + notes)

        if problems.isEmpty {
            record(notes.isEmpty ? .ok : .degraded, notes.isEmpty
                   ? "Live, stream health \(status.streamHealth ?? "unknown")"
                   : notes.joined(separator: "; ").capitalizedFirst)
            recovered()
        } else {
            failed(problems.joined(separator: "; ").capitalizedFirst, restart: true)
        }
    }

    private func record(_ health: Health, _ summary: String) {
        watchdogHistory.append(WatchdogCheck(time: .now, health: health, summary: summary))
        if watchdogHistory.count > 24 { watchdogHistory.removeFirst(watchdogHistory.count - 24) }
        LogFile.append("watchdog: \(health): \(summary)")
    }

    private func failed(_ summary: String, restart: Bool) {
        let settings = WatchdogSettings()
        record(.down, summary)
        watchdogFailures += 1
        if restart, settings.restartWhenDown {
            log(.down, "Watchdog: \(summary). Restarting the stream (failed check \(watchdogFailures)).")
            restartStreaming()
        } else {
            log(.down, "Watchdog: \(summary) (failed check \(watchdogFailures)).")
        }
        if watchdogFailures == settings.alertAfter {
            alert("The stream has been down for \(watchdogFailures) checks in a row: \(summary).")
            downAlertSent = true
        }
    }

    private func recovered() {
        if watchdogFailures > 0 { log(.ok, "Watchdog: the stream is back") }
        if downAlertSent, WatchdogSettings().notifyRecovered {
            alert("The stream is back up.")
        }
        watchdogFailures = 0
        downAlertSent = false
    }

    func alertSignInExpired() {
        guard !signInAlertSent, WatchdogSettings().notifySignIn else { return }
        signInAlertSent = true
        alert("YouTube sign-in stopped working. Open Brookcam › Settings › YouTube and sign in again.")
    }

    /// Sends a Pushover alert if Pushover is set up; logs either way.
    func alert(_ message: String) {
        Task {
            do {
                try await Pushover.send(message)
                log(.idle, "Sent alert: \(message)")
            } catch Pushover.Failure.notSetUp {
                LogFile.append("alert not sent (Pushover not set up): \(message)")
            } catch {
                log(.degraded, "Couldn't send an alert: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Tiles

    /// googleapis.com, and when that fails, whether the router answers, so
    /// the tile can say which side of the router the problem is on.
    private func checkInternet() async -> Bool {
        let online = await NetworkCheck.google()
        var routerAnswers: Bool?
        if !online { routerAnswers = await NetworkCheck.routerAnswers() }
        updateStep("Internet") {
            $0.health = online ? .ok : .down
            $0.status = online ? "Online" : "Can't reach YouTube"
            $0.detail = switch routerAnswers {
            case nil: "googleapis.com checked \(Date.now.formatted(date: .omitted, time: .shortened))"
            case true?: "The router answers, so the problem is the internet connection"
            case false?: "The router doesn't answer either. Check this Mac's network cable or Wi-Fi."
            }
        }
        return online
    }

    private func updateYouTubeTile(_ status: YouTubeAPI.WatchdogStatus, problems: [String]) {
        updateStep("YouTube") {
            let live = status.liveBroadcastID != nil
            $0.health = !live || status.streamHealth == "noData" ? .down : (problems.isEmpty ? .ok : .degraded)
            $0.status = live ? (status.embeddable == false ? "Live, embedding off" : "Live") : "Not live"
            $0.detail = [
                status.streamHealth.map { "Stream health: \($0)" },
                status.viewers.map { "\($0) watching" },
            ].compactMap { $0 }.joined(separator: " · ")
            $0.checks = "Checked \(Date.now.formatted(date: .omitted, time: .shortened))"
        }
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// Pushover alerts (notify in watchdog.sh). The app token and user key are
/// kept in the Keychain.
nonisolated enum Pushover {
    enum Failure: LocalizedError {
        case notSetUp
        case rejected(String)
        var errorDescription: String? {
            switch self {
            case .notSetUp: "Pushover isn't set up. Enter the app token and user key in Settings › Watchdog."
            case .rejected(let why): "Pushover said: \(why)"
            }
        }
    }

    static func send(_ message: String) async throws {
        let token = Keychain.read(.pushoverToken), user = Keychain.read(.pushoverUser)
        guard !token.isEmpty, !user.isEmpty else { throw Failure.notSetUp }
        var request = URLRequest(url: URL(string: "https://api.pushover.net/1/messages.json")!, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let form = ["token": token, "user": user, "title": "Brookcam", "message": message]
        request.httpBody = Data(form.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&").utf8)
        let (data, _) = try await URLSession.shared.data(for: request)
        struct Reply: Decodable { var status: Int?; var errors: [String]? }
        let reply = try? JSONDecoder().decode(Reply.self, from: data)
        guard reply?.status == 1 else {
            throw Failure.rejected(reply?.errors?.joined(separator: "; ") ?? "an unreadable reply")
        }
    }
}
