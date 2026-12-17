import Foundation

/// Where the stream supervisor is (run.sh's loop).
enum StreamPhase: Equatable {
    case stopped
    /// Refused to start; the reason says what to fix.
    case blocked(String)
    case waitingForNetwork
    case preparing
    /// ffmpeg is running. `youtubeLive` in the model says whether YouTube shows it.
    case sending(since: Date)
    case retrying(at: Date, reason: String)
}

extension AppModel {
    var isRunning: Bool {
        switch phase {
        case .stopped, .blocked: false
        default: true
        }
    }

    func startStreaming() {
        guard supervisor == nil else { return }
        phase = .preparing
        // Without this, macOS may nap Brookcam in the background (delaying its
        // checks) or put an idle Mac to sleep mid-stream.
        streamingActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled],
            reason: "Streaming the camera to YouTube")
        supervisor = Task {
            await supervise()
            supervisor = nil
            if let activity = streamingActivity { ProcessInfo.processInfo.endActivity(activity) }
            streamingActivity = nil
        }
    }

    func stopStreaming() {
        supervisor?.cancel()
        retryWait?.cancel()
        ffmpegProcess?.stop()
    }

    /// Stops ffmpeg and starts again straight away, skipping any wait.
    func restartStreaming() {
        guard isRunning else { return startStreaming() }
        restartRequested = true
        retryWait?.cancel()
        ffmpegProcess?.stop()
    }

    /// For quitting: ffmpeg would otherwise keep streaming without Brookcam.
    func shutDownStream() {
        supervisor?.cancel()
        ffmpegProcess?.stopAndWait(seconds: 4)
    }

    // MARK: - The loop

    private func supervise() async {
        if let problem = await refuseToStart() {
            phase = .blocked(problem)
            log(.down, "Can't start streaming: \(problem)")
            return
        }
        log(.ok, "Streaming started")
        while !Task.isCancelled {
            phase = .waitingForNetwork
            await waitForNetwork()
            if Task.isCancelled { break }

            phase = .preparing
            await prepareOnYouTube()
            try? await Task.sleep(for: .seconds(5))   // give YouTube a moment, as run.sh did
            if Task.isCancelled { break }

            let fixEmbedding = UserDefaults.standard.object(forKey: "keepEmbedding") == nil || UserDefaults.standard.bool(forKey: "keepEmbedding")
            let api = youtube
            let watcher = auth.isSignedIn ? Task {
                await api.ensureEmbeddable(fix: fixEmbedding) { event in
                    await MainActor.run { self.handle(event) }
                }
            } : nil

            let started = Date.now
            phase = .sending(since: started)
            let why = await runFFmpeg()
            watcher?.cancel()
            youtubeLive = false
            updateStep("Encoder") { $0.health = .idle; $0.status = "Stopped" }
            if Task.isCancelled { break }

            if restartRequested {
                restartRequested = false
                log(.idle, "Restarting the stream")
                continue
            }
            let ran = Date.now.timeIntervalSince(started)
            // Like run.sh: a quick exit is usually the network or camera, so wait longer.
            let wait: TimeInterval = ran < 30 ? 300 : 30
            let ranFor = Duration.seconds(ran).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2))
            log(.degraded, "The stream stopped after \(ranFor): \(why). Trying again in \(wait == 300 ? "5 minutes" : "30 seconds").")
            phase = .retrying(at: Date.now.addingTimeInterval(wait), reason: why)
            let pause = Task { _ = try? await Task.sleep(for: .seconds(wait)) }
            retryWait = pause
            await pause.value
            retryWait = nil
            restartRequested = false
        }
        phase = .stopped
        log(.idle, "Streaming stopped")
    }

    /// Things that must be fixed before streaming can start.
    private func refuseToStart() async -> String? {
        let config = CameraConfig.load()
        if config.host.isEmpty { return "set the camera address in Settings › Camera." }
        if Keychain.read(.streamKey).isEmpty { return "sign in and choose a stream key in Settings › YouTube." }

        let scan = await Task.detached { StreamConflicts.scan() }.value
        for pid in scan.orphans {
            kill(pid, SIGINT)
            log(.degraded, "Stopped an ffmpeg left behind by an earlier Brookcam (pid \(pid))")
        }
        if !scan.orphans.isEmpty { try? await Task.sleep(for: .seconds(2)) }
        return scan.blocking
    }

    /// run.sh's wait_for_network: YouTube and the camera must both answer
    /// three checks in a row (the network can come up and drop again while a
    /// Mac starts). After 3 minutes it gives up and tries anyway.
    private func waitForNetwork() async {
        let host = CameraConfig.load().host
        var good = 0, waited = 0
        while good < 3, !Task.isCancelled {
            async let google = NetworkCheck.google()
            async let camera = NetworkCheck.tcp(host: host, port: 554)
            let (g, c) = await (google, camera)
            updateStep("Internet") {
                $0.health = g ? .ok : .down
                $0.status = g ? "Online" : "Can't reach YouTube"
                $0.detail = "googleapis.com checked \(Date.now.formatted(date: .omitted, time: .shortened))"
            }
            if g && c {
                good += 1
                if good == 3 { break }
            } else {
                good = 0
                if waited == 0 {
                    log(.degraded, g ? "Waiting for the camera to answer at \(host)…" : "Waiting for the internet…")
                }
            }
            try? await Task.sleep(for: .seconds(2))
            waited += 2
            if waited >= 180 {
                log(.degraded, "The network or camera still isn't answering after 3 minutes; trying anyway")
                return
            }
        }
        if waited > 4, !Task.isCancelled { log(.ok, "The network and camera are up after \(waited) seconds") }
    }

    /// create-broadcast.sh then cleanup-broadcasts.sh. Neither is fatal:
    /// ffmpeg still starts, as with run.sh.
    private func prepareOnYouTube() async {
        guard auth.isSignedIn else {
            log(.degraded, "Not signed in to YouTube, so no broadcast was prepared. Streaming to the saved stream key anyway.")
            return
        }
        let defaults = UserDefaults.standard
        let template = defaults.string(forKey: "broadcastTitle") ?? "Brookcam - {date}"
        let privacy = defaults.string(forKey: "broadcastPrivacy") ?? "public"
        let title = YouTubeAPI.title(from: template)
        do {
            let prepared = try await youtube.prepareBroadcast(
                title: title, privacy: privacy, streamID: defaults.string(forKey: "youtubeStreamID"))
            currentBroadcast = prepared.broadcast
            if let stuck = prepared.deletedStuck {
                log(.degraded, "Deleted a broadcast that was stuck as “upcoming” (\(stuck))")
            }
            log(.ok, prepared.reused
                ? "Reconnecting to the broadcast that's already on: \(prepared.broadcast.title)"
                : "Created today's broadcast: \(title) (\(privacy))")
        } catch {
            log(.degraded, "Couldn't get the YouTube broadcast ready (\(error.localizedDescription)). Streaming anyway.")
        }

        let keepDays = defaults.object(forKey: "keepDays") == nil ? 7 : max(1, defaults.integer(forKey: "keepDays"))
        do {
            let cleanup = try await youtube.cleanUp(
                prefix: YouTubeAPI.cleanupPrefix(for: template), keepDays: keepDays, dryRun: false)
            if !cleanup.deleted.isEmpty {
                log(.idle, "Deleted \(cleanup.deleted.count) finished broadcast\(cleanup.deleted.count == 1 ? "" : "s") older than \(keepDays) days")
            }
            for failure in cleanup.failures { log(.degraded, "Couldn't delete \(failure)") }
            if cleanup.left > 0 { log(.idle, "\(cleanup.left) more old broadcasts will be deleted next time") }
        } catch {
            log(.degraded, "Couldn't delete old broadcasts: \(error.localizedDescription)")
        }
    }

    /// Runs the stream until ffmpeg exits; returns a short reason.
    private func runFFmpeg() async -> String {
        var command = CameraConfig.load().command
        command.streamKey = Keychain.read(.streamKey)
        let redactor = command
        let process = FFmpegProcess(
            arguments: command.streamingArguments(),
            onLine: { LogFile.append("ffmpeg: " + redactor.redact($0)) },
            onProgress: { progress in Task { @MainActor in self.show(progress) } })
        ffmpegProcess = process
        updateStep("Encoder") { $0.health = .ok; $0.status = "Starting"; $0.detail = "Connecting to the camera and YouTube" }
        LogFile.append("starting ffmpeg: " + command.redactedCommandLine)
        let status = await process.run()
        ffmpegProcess = nil
        return Self.explainExit(status, signaled: process.wasSignaled, lines: process.lastLines.map(redactor.redact))
    }

    private func show(_ progress: [String: String]) {
        guard ffmpegProcess != nil else { return }
        let fps = progress["fps"].flatMap(Double.init) ?? 0
        let kbps = progress["bitrate"].flatMap { Double($0.replacingOccurrences(of: "kbits/s", with: "")) }
        let speed = progress["speed"].flatMap { Double($0.replacingOccurrences(of: "x", with: "")) }
        updateStep("Encoder") {
            $0.health = (speed ?? 1) >= 0.9 ? .ok : .degraded
            $0.status = (speed ?? 1) >= 0.9 ? "Encoding" : "Falling behind"
            $0.detail = [
                String(format: "%.0f fps", fps),
                kbps.map { String(format: "%.1f Mbps", $0 / 1000) },
                speed.map { String(format: "speed %.2f×", $0) },
            ].compactMap { $0 }.joined(separator: " · ")
        }
    }

    private func handle(_ event: YouTubeAPI.EmbedEvent) {
        switch event {
        case .live:
            youtubeLive = true
            log(.ok, "YouTube is showing the stream live")
        case .turnedOn:
            log(.ok, "Turned embedding back on (YouTube turns it off when a broadcast goes live)")
        case .failed(_, let why):
            log(.degraded, "Couldn't turn embedding on: \(why)")
        case .confirmed:
            LogFile.append("embedding confirmed")
        case .gaveUp:
            log(.degraded, "YouTube still doesn't show the stream as live after 15 minutes")
        }
    }

    /// One line on why ffmpeg ended, from its last messages.
    nonisolated static func explainExit(_ status: Int32, signaled: Bool, lines: [String]) -> String {
        // Warnings ffmpeg prints during normal streaming, never the reason it stopped.
        let harmless = ["frames duplicated", "color range not set", "failed to update header"]
        let lines = lines.filter { line in !harmless.contains { line.lowercased().contains($0) } }
        if signaled, lines.isEmpty { return "ffmpeg was stopped unexpectedly (signal \(status))" }
        let text = lines.joined(separator: "\n").lowercased()
        if text.contains("rtsp"), text.contains("refused") || text.contains("timed out") || text.contains("no route") {
            return "lost the camera"
        }
        if text.contains("rtmp") || text.contains("broken pipe") || text.contains("connection reset") {
            return "YouTube closed the connection"
        }
        if text.contains("401") { return "the camera rejected the password" }
        let last = lines.last(where: { $0.lowercased().contains("error") || $0.lowercased().contains("failed") }) ?? lines.last
        return last.map { "ffmpeg said “\($0)”" }
            ?? (signaled ? "ffmpeg was stopped unexpectedly (signal \(status))" : "ffmpeg exited with status \(status)")
    }
}

/// Other streamers on this Mac. Two encoders on one stream key break the
/// broadcast, so Brookcam won't start alongside run.sh or another ffmpeg.
nonisolated enum StreamConflicts {
    struct Scan {
        var blocking: String?
        /// Brookcam ffmpegs whose Brookcam is gone (it crashed or was killed).
        var orphans: [Int32] = []
    }

    static func scan() -> Scan {
        let ps = Process()
        ps.executableURL = URL(filePath: "/bin/ps")
        ps.arguments = ["-axww", "-o", "pid=,ppid=,command="]
        let pipe = Pipe()
        ps.standardOutput = pipe
        guard (try? ps.run()) != nil else { return Scan() }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        ps.waitUntilExit()

        var scan = Scan()
        let me = getpid()
        for line in output.split(separator: "\n") {
            let fields = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard fields.count == 3, let pid = Int32(fields[0]), let ppid = Int32(fields[1]) else { continue }
            let command = String(fields[2])
            let program = command.split(separator: " ").first.map { ($0 as Substring).split(separator: "/").last ?? $0 } ?? ""
            if command.contains(#/(^|[\/ ])run\.sh( |$)/#) {
                scan.blocking = "the old run.sh script is streaming on this Mac (process \(pid)). Close its Terminal window first."
            } else if program == "ffmpeg" {
                if command.contains("/Contents/Helpers/ffmpeg") {
                    if ppid == 1 { scan.orphans.append(pid) }
                    else if ppid != me { scan.blocking = "another copy of Brookcam is already streaming." }
                } else if command.contains("rtmp://") || command.contains("rtsp://") {
                    scan.blocking = "another ffmpeg is already streaming on this Mac (process \(pid))."
                }
            }
        }
        return scan
    }
}
