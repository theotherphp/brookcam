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
    var isStreaming = false

    var steps: [PipelineStep] = [
        PipelineStep(id: "Camera", health: .idle, status: "Not checked yet",
                     detail: "Set the camera address in Settings › Camera"),
        PipelineStep(id: "Encoder", health: .idle, status: "Stopped",
                     detail: "Checking ffmpeg…"),
        PipelineStep(id: "Internet", health: .idle, status: "Not checked yet",
                     detail: "Checks that googleapis.com answers"),
        PipelineStep(id: "YouTube", health: .idle, status: "Not signed in",
                     detail: "Sign in under Settings › YouTube"),
    ]

    var events: [ActivityEvent] = [
        ActivityEvent(time: .now, health: .idle, message: "Brookcam opened"),
    ]

    func log(_ health: Health, _ message: String) {
        events.insert(ActivityEvent(time: .now, health: health, message: message), at: 0)
        eventLog.log("\(String(describing: health), privacy: .public): \(message, privacy: .public)")
    }

    private func updateStep(_ id: String, _ change: (inout PipelineStep) -> Void) {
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

    #if DEBUG
    /// Step 2 check that the Local Network permission is attributed to
    /// Brookcam: launch with `--args -probeLocalNetwork <LAN host>` and the
    /// bundled ffmpeg opens an RTSP connection to port 554 on that host.
    /// "No route to host" means the permission is denied; "Connection refused"
    /// or an RTSP error means the connection got through.
    func probeLocalNetworkIfAsked() async {
        guard let host = UserDefaults.standard.string(forKey: "probeLocalNetwork") else { return }
        log(.idle, "Local network probe: connecting to \(host):554 from ffmpeg")
        let out = try? await FFmpeg.run([
            "-hide_banner", "-loglevel", "error",
            "-rtsp_transport", "tcp", "-timeout", "3000000",
            "-i", "rtsp://\(host):554/", "-frames:v", "1", "-f", "null", "-",
        ])
        let lines = (out?.text ?? "could not run ffmpeg").split(separator: "\n")
        let line = lines.last(where: { $0.contains("rror") || $0.contains("route") }) ?? lines.last ?? "no output"
        let blocked = line.contains("No route to host")
        log(blocked ? .down : .ok,
            "Local network probe: \(blocked ? "BLOCKED" : "got through") (exit \(out?.status ?? -1)): \(line)")
    }
    #endif

    var health: Health {
        if steps.contains(where: { $0.health == .down }) { return .down }
        if steps.contains(where: { $0.health == .degraded }) { return .degraded }
        return isStreaming ? .ok : .idle
    }

    var headline: String { isStreaming ? "Live on YouTube" : "Not streaming" }

    var subheadline: String {
        isStreaming
            ? "Nothing needs your attention."
            : "Nothing is being sent to YouTube. Streaming arrives in a later step."
    }
}
