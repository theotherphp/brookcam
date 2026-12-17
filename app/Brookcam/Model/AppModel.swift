import SwiftUI
import Observation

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
                     detail: "ffmpeg arrives in step 2"),
        PipelineStep(id: "Internet", health: .idle, status: "Not checked yet",
                     detail: "Checks that googleapis.com answers"),
        PipelineStep(id: "YouTube", health: .idle, status: "Not signed in",
                     detail: "Sign in under Settings › YouTube"),
    ]

    var events: [ActivityEvent] = [
        ActivityEvent(time: .now, health: .idle, message: "Brookcam opened"),
    ]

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
