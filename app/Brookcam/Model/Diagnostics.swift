import AppKit
import ServiceManagement

/// General › Copy diagnostic report: what status.sh printed, plus the app's
/// own state, ready to paste into a message. Never includes the camera
/// password, stream key, Pushover keys or the YouTube sign-in.
extension AppModel {
    func diagnosticReport() async -> String {
        let d = UserDefaults.standard
        let info = Bundle.main.infoDictionary ?? [:]
        let uptime = Duration.seconds(ProcessInfo.processInfo.systemUptime)
            .formatted(.units(allowed: [.days, .hours, .minutes], width: .abbreviated))
        func set(_ item: Keychain.Item) -> String { Keychain.read(item).isEmpty ? "not set" : "set" }
        func yn(_ key: String, _ fallback: Bool = true) -> String {
            (d.object(forKey: key) as? Bool ?? fallback) ? "on" : "off"
        }

        var r: [String] = []
        r.append("Brookcam diagnostic report, \(Date.now.formatted(date: .abbreviated, time: .standard))")
        r.append("")
        r.append("== This Mac ==")
        r.append("Brookcam \(info["CFBundleShortVersionString"] ?? "?") (\(info["CFBundleVersion"] ?? "?")), ffmpeg \(await FFmpeg.version() ?? "MISSING")")
        r.append("macOS \(ProcessInfo.processInfo.operatingSystemVersionString.replacingOccurrences(of: "Version ", with: "")), up \(uptime)")
        r.append("Open at login: \(SMAppService.mainApp.status == .enabled ? "on" : "off"); start streaming on open: \(yn("startStreamingOnOpen"))")
        let scan = await Task.detached { StreamConflicts.scan() }.value
        r.append("Other streamers: \(scan.blocking ?? "none")\(scan.orphans.isEmpty ? "" : "; orphaned ffmpeg \(scan.orphans)")")
        r.append("")
        r.append("== Status ==")
        r.append("\(headline): \(subheadline)")
        for step in steps {
            r.append("\(step.id): \(step.health) · \(step.status) · \(step.detail)\(step.checks.map { " · \($0)" } ?? "")")
        }
        if let b = currentBroadcast { r.append("Broadcast: \(b.title) (\(b.id))") }
        r.append("")
        r.append("== Settings ==")
        r.append("Camera: \(d.string(forKey: CameraConfig.addressKey) ?? "?") as \(d.string(forKey: CameraConfig.userKey) ?? CameraConfig.defaultUser), password \(set(.cameraPassword))")
        let account = switch auth.state {
        case .signedIn(let channel): "signed in as \(channel)"
        case .signingIn: "signing in"
        case .signedOut: "not signed in"
        case .expired: "SIGN-IN EXPIRED"
        }
        r.append("YouTube: \(account), stream \(d.string(forKey: "youtubeStreamID") ?? "none"), key \(set(.streamKey))")
        r.append("Broadcast title \(d.string(forKey: "broadcastTitle") ?? "Brookcam - {date}"), privacy \(d.string(forKey: "broadcastPrivacy") ?? "public"), keep embedding \(yn("keepEmbedding")), delete after \(d.object(forKey: "keepDays") as? Int ?? 7) days")
        r.append("Watchdog \(yn("watchdogEnabled")) every \(d.object(forKey: "watchdogMinutes") as? Int ?? 5) min, restart \(yn("restartWhenDown")), alert after \(d.object(forKey: "alertAfter") as? Int ?? 3), Pushover token \(set(.pushoverToken)), user key \(set(.pushoverUser))")
        r.append("")
        r.append("== Watchdog checks ==")
        if watchdogHistory.isEmpty { r.append("none yet (the first check is a few minutes after streaming starts)") }
        r += watchdogHistory.suffix(12).map { "\($0.time.formatted(date: .omitted, time: .shortened))  \($0.health)  \($0.summary)" }
        r.append("")
        r.append("== Today (newest first) ==")
        r += events.prefix(40).map { "\($0.time.formatted(date: .omitted, time: .standard))  \($0.health)  \($0.message)" }
        r.append("")
        r.append("== Last 30 log lines (\(LogFile.url.path)) ==")
        if let log = try? String(contentsOf: LogFile.url, encoding: .utf8) {
            r += log.split(separator: "\n").suffix(30).map(String.init)
        }
        // Belt and braces: the log is already redacted, but scrub again.
        var command = CameraConfig.load().command
        command.streamKey = Keychain.read(.streamKey)
        return command.redact(r.joined(separator: "\n"))
    }
}
