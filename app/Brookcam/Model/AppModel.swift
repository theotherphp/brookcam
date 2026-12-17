import SwiftUI
import Observation
import os

/// Today events also go to the system log, readable with
/// `log show --predicate 'subsystem == "com.brookcam.Brookcam"'`.
nonisolated private let eventLog = Logger(subsystem: "com.brookcam.Brookcam", category: "events")

/// Stoplight status shared by the headline, the pipeline tiles and the
/// watchdog. Red never means "live": it always means something is down.
enum Health {
    case ok, degraded, down, idle

    var color: Color {
        switch self {
        case .ok: .green
        case .degraded: .orange
        case .down: .red
        case .idle: .gray
        }
    }
}

/// One tile of the Camera → Encoder → Internet → YouTube strip.
struct PipelineStep: Identifiable {
    let id: String
    var health: Health
    var status: String
    var detail: String
    var checks: String?
}

struct ActivityEvent: Identifiable {
    let id = UUID()
    let time: Date
    let health: Health
    let message: String
}

/// Everything the main window shows. Step 1 fills it with placeholders; the
/// later steps replace them with live state.
@Observable
final class AppModel {
    static let shared = AppModel()

    let auth = GoogleAuth()
    var youtube: YouTubeAPI { YouTubeAPI(auth: auth) }

    var steps: [PipelineStep] = [
        PipelineStep(id: "Camera", health: .idle, status: "Not checked yet",
                     detail: "Grabs a frame every 5 minutes"),
        PipelineStep(id: "Encoder", health: .idle, status: "Stopped",
                     detail: "Checking ffmpeg…"),
        PipelineStep(id: "Internet", health: .idle, status: "Not checked yet",
                     detail: "Checks that googleapis.com answers"),
        PipelineStep(id: "YouTube", health: .idle, status: "Not signed in",
                     detail: "Sign in under Settings › YouTube"),
    ]

    // Streaming state; the logic is in Streaming.swift.
    var phase = StreamPhase.stopped
    /// YouTube reports the broadcast as live (not just that ffmpeg is sending).
    var youtubeLive = false
    var currentBroadcast: Broadcast?
    @ObservationIgnored var supervisor: Task<Void, Never>?
    @ObservationIgnored var ffmpegProcess: FFmpegProcess?
    @ObservationIgnored var retryWait: Task<Void, Never>?
    @ObservationIgnored var restartRequested = false

    // Watchdog state; the logic is in Watchdog.swift.
    var watchdogHistory: [WatchdogCheck] = []
    var viewers: Int?
    @ObservationIgnored var watchdogFailures = 0
    @ObservationIgnored var downAlertSent = false
    @ObservationIgnored var signInAlertSent = false
    @ObservationIgnored var backgroundTasks: [Task<Void, Never>] = []
    /// Keeps App Nap and idle sleep away while streaming.
    @ObservationIgnored var streamingActivity: NSObjectProtocol?

    var isStreaming: Bool {
        if case .sending = phase { youtubeLive } else { false }
    }

    var events: [ActivityEvent] = [
        ActivityEvent(time: .now, health: .idle, message: "Brookcam opened"),
    ]

    func log(_ health: Health, _ message: String) {
        events.insert(ActivityEvent(time: .now, health: health, message: message), at: 0)
        if events.count > 500 { events.removeLast(events.count - 500) }
        eventLog.log("\(String(describing: health), privacy: .public): \(message, privacy: .public)")
        LogFile.append("\(health): \(message)")
    }

    func updateStep(_ id: String, _ change: (inout PipelineStep) -> Void) {
        guard let i = steps.firstIndex(where: { $0.id == id }) else { return }
        change(&steps[i])
    }

    /// Confirms the bundled ffmpeg runs, and shows its version on the Encoder tile.
    func checkEncoder() async {
        if let version = await FFmpeg.version() {
            updateStep("Encoder") { $0.detail = "ffmpeg \(version), Apple hardware H.264" }
        } else {
            updateStep("Encoder") {
                $0.health = .down
                $0.status = "ffmpeg is missing"
                $0.detail = "Reinstall Brookcam"
            }
            log(.down, "The bundled ffmpeg would not start")
        }
    }

    // MARK: YouTube

    func signIn() async throws {
        let channel = try await auth.signIn()
        signInAlertSent = false
        log(.ok, "Signed in to YouTube as \(channel)")
        updateYouTubeTile()
    }

    func signOut() {
        auth.signOut()
        log(.idle, "Signed out of YouTube on this Mac")
        updateYouTubeTile()
    }

    /// Confirms the saved sign-in still works (YouTube answers with the channel).
    func checkYouTube() async {
        guard auth.state != .signedOut else { return updateYouTubeTile() }
        do {
            if let channel = try await youtube.myChannel() {
                UserDefaults.standard.set(channel.id, forKey: "youtubeChannelID")
            }
        } catch GoogleAuthError.signInExpired {
            log(.down, GoogleAuthError.signInExpired.localizedDescription)
            alertSignInExpired()
        } catch {
            log(.degraded, "Couldn't check the YouTube sign-in: \(error.localizedDescription)")
        }
        updateYouTubeTile()
    }

    #if DEBUG
    /// `open Brookcam.app --args -selfTest youtube`: exercises the broadcast
    /// code without changing anything on YouTube, logging each result.
    /// prepareBroadcast and ensureEmbeddable only run when they can't change
    /// anything: a broadcast is already live (so it is reused) and its video
    /// is already embeddable (so it is only read).
    func selfTestYouTubeIfAsked() async {
        guard UserDefaults.standard.string(forKey: "selfTest") == "youtube" else { return }
        let api = youtube
        let template = UserDefaults.standard.string(forKey: "broadcastTitle") ?? "Brookcam - {date}"
        log(.idle, "Self-test: title would be “\(YouTubeAPI.title(from: template))”, cleanup prefix “\(YouTubeAPI.cleanupPrefix(for: template))”")
        do {
            let recent = try await api.recentBroadcasts(count: 5)
            for r in recent {
                log(.idle, "Self-test: recent \(r.broadcast.title) [\(r.broadcast.status?.lifeCycleStatus ?? "?")] embeddable=\(r.embeddable.map(String.init) ?? "?") started=\(r.started.map { $0.formatted() } ?? "?")")
            }
            let cleanup = try await api.cleanUp(prefix: YouTubeAPI.cleanupPrefix(for: template), keepDays: 7, dryRun: true)
            log(.idle, "Self-test: cleanup dry run: \(cleanup.due.count) due: \(cleanup.due.prefix(3).map(\.title))")
            guard let live = try await api.liveBroadcastID() else {
                log(.degraded, "Self-test: nothing is live, so prepareBroadcast and ensureEmbeddable were skipped")
                return
            }
            let prepared = try await api.prepareBroadcast(
                title: YouTubeAPI.title(from: template), privacy: "public",
                streamID: UserDefaults.standard.string(forKey: "youtubeStreamID"))
            log(prepared.reused && prepared.broadcast.id == live ? .ok : .down,
                "Self-test: prepareBroadcast reused=\(prepared.reused) id matches live=\(prepared.broadcast.id == live)")
            guard recent.first(where: { $0.id == live })?.embeddable == true else {
                log(.degraded, "Self-test: live video isn't embeddable, so ensureEmbeddable was skipped")
                return
            }
            await api.ensureEmbeddable { event in
                await MainActor.run { self.log(.idle, "Self-test: embed event \(event)") }
            }
            log(.ok, "Self-test: done")
        } catch {
            log(.down, "Self-test failed: \(error.localizedDescription)")
        }
    }
    #endif

    func updateYouTubeTile() {
        updateStep("YouTube") {
            switch auth.state {
            case .signedOut, .signingIn:
                $0.health = .idle
                $0.status = "Not signed in"
                $0.detail = "Sign in under Settings › YouTube"
            case .signedIn(let channel):
                $0.health = .ok
                $0.status = "Signed in"
                $0.detail = channel
            case .expired:
                $0.health = .down
                $0.status = "Sign-in stopped working"
                $0.detail = "Sign in again in Settings › YouTube"
            }
        }
    }

    // MARK: Camera

    /// The latest frame from the camera, for the main window.
    var snapshot: NSImage?
    var lastCameraCheck: CameraCheck.Result?
    var isCheckingCamera = false

    /// Grabs a frame and updates the Camera tile and the snapshot. Logs to
    /// Today only when the result changes, so a 24/7 check doesn't flood it.
    func checkCamera() async {
        guard !isCheckingCamera else { return }
        isCheckingCamera = true
        defer { isCheckingCamera = false }
        updateStep("Camera") { $0.status = "Checking…" }

        let previous = lastCameraCheck
        let result = await CameraCheck.run(.load())
        lastCameraCheck = result
        if let jpeg = result.jpeg { snapshot = NSImage(data: jpeg) }

        let time = result.time.formatted(date: .omitted, time: .shortened)
        updateStep("Camera") {
            $0.health = result.ok ? .ok : .down
            $0.status = result.ok ? "Sending video" : "Not working"
            $0.detail = result.ok ? "\(result.video ?? "Low-res feed") · checked \(time)" : result.summary
        }
        if previous?.ok != result.ok || previous?.summary != result.summary {
            log(result.ok ? .ok : .down, result.ok ? "Camera: \(result.summary)" : "Camera problem: \(result.summary)")
        }
    }

    /// Checks the camera now and then every 5 minutes, for as long as
    /// Brookcam is open.
    func monitorCamera() async {
        while !Task.isCancelled {
            await checkCamera()
            try? await Task.sleep(for: .seconds(5 * 60))
        }
    }


    var health: Health {
        switch phase {
        case .blocked: return .down
        case .retrying: return .degraded
        case .stopped: return .idle
        default: break
        }
        if steps.contains(where: { $0.health == .down }) { return .down }
        if steps.contains(where: { $0.health == .degraded }) { return .degraded }
        return isStreaming ? .ok : .degraded
    }

    var headline: String {
        switch phase {
        case .stopped: "Not streaming"
        case .blocked: "Can't start"
        case .waitingForNetwork: "Waiting for the network"
        case .preparing: "Starting"
        case .sending: youtubeLive ? "Live on YouTube" : "Starting"
        case .retrying: "Reconnecting"
        }
    }

    var subheadline: String {
        switch phase {
        case .stopped:
            "Nothing is being sent to YouTube."
        case .blocked(let why):
            "Brookcam can't start streaming: \(why)"
        case .waitingForNetwork:
            "Checking that YouTube and the camera both answer before starting."
        case .preparing:
            "Getting today's YouTube broadcast ready."
        case .sending:
            youtubeLive
                ? (health == .ok ? "Nothing needs your attention." : "Streaming, but something below needs a look.")
                : "Sending video. YouTube usually shows it as live within a minute."
        case .retrying(let at, let reason):
            "The stream stopped (\(reason)). Trying again at \(at.formatted(date: .omitted, time: .shortened))."
        }
    }
}
