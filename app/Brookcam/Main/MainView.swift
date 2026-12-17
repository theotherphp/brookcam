import SwiftUI

struct MainView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                HStack(alignment: .top, spacing: 16) {
                    CameraPreview()
                        .frame(maxWidth: .infinity)
                    StatusCard()
                        .frame(width: 360)
                }
                PipelineStrip(steps: model.steps)
                HStack(alignment: .top, spacing: 16) {
                    WatchdogCard()
                        .frame(width: 360)
                    TodayCard(events: model.events)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(20)
        }
        .frame(minWidth: 900, minHeight: 640)
        .background(Color(nsColor: .windowBackgroundColor))
        .toolbar {
            ToolbarItem {
                Button("Watch on YouTube") {
                    if let id = UserDefaults.standard.string(forKey: "youtubeChannelID") {
                        NSWorkspace.shared.open(URL(string: "https://www.youtube.com/channel/\(id)/live")!)
                    }
                }
                .disabled(!model.auth.isSignedIn)
                .help(model.auth.isSignedIn ? "Opens the channel's live page" : "Available once you have signed in to YouTube")
            }
            ToolbarItem {
                Button { openSettings() } label: {
                    Label("Settings", systemImage: "gearshape")
                }
                .labelStyle(.titleAndIcon)
            }
        }
    }
}

// MARK: - Cards

private struct CameraPreview: View {
    @Environment(AppModel.self) private var model

    /// LIVE only when YouTube says so; red is never used to mean live.
    private var badge: (text: String, color: Color) {
        switch model.phase {
        case .stopped: ("STOPPED", .gray)
        case .blocked, .retrying: ("OFFLINE", .red)
        case .sending where model.youtubeLive: ("LIVE", .green)
        default: ("STARTING", .orange)
        }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 10)
                .fill(.quaternary)
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay {
                    if let snapshot = model.snapshot {
                        Image(nsImage: snapshot)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    } else {
                        VStack(spacing: 6) {
                            Image(systemName: "video.slash")
                                .font(.largeTitle)
                            Text(model.isCheckingCamera ? "Getting a picture…" : "No picture yet")
                        }
                        .foregroundStyle(.secondary)
                    }
                }
                .clipShape(.rect(cornerRadius: 10))
                .overlay(alignment: .bottomTrailing) {
                    if let check = model.lastCameraCheck, model.snapshot != nil {
                        Text(check.ok ? "Snapshot \(check.time.formatted(date: .omitted, time: .shortened))"
                                      : "Old snapshot: camera not answering")
                            .font(.caption)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(.black.opacity(0.55), in: .rect(cornerRadius: 4))
                            .padding(10)
                    }
                }
            Text(badge.text)
                .font(.caption.bold())
                .tracking(0.5)
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(badge.color, in: .rect(cornerRadius: 4))
                .padding(12)
        }
    }
}

private struct StatusCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Circle()
                    .fill(model.health.color)
                    .frame(width: 14, height: 14)
                Text(model.headline)
                    .font(.title.bold())
            }
            Text(model.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 10) {
                GridRow {
                    Detail(label: "Broadcast", value: model.currentBroadcast?.title ?? "—")
                    Detail(label: "Privacy", value: model.currentBroadcast?.status?.privacyStatus?.capitalized ?? "—")
                }
                GridRow {
                    Detail(label: "Started", value: startedText)
                    Detail(label: "Watching now", value: model.isStreaming ? model.viewers.map(String.init) ?? "—" : "—")
                }
            }
            Spacer(minLength: 0)
            HStack {
                Button(model.isRunning ? "Stop streaming" : "Start streaming") {
                    model.isRunning ? model.stopStreaming() : model.startStreaming()
                }
                    .buttonStyle(.borderedProminent)
                    .tint(model.isRunning ? .red : .accentColor)
                    .controlSize(.large)
                    .frame(maxWidth: .infinity)
                Button("Restart") { model.restartStreaming() }
                    .controlSize(.large)
                    .disabled(!model.isRunning)
            }
        }
        .card()
    }
}

extension StatusCard {
    fileprivate var startedText: String {
        if case .sending(let since) = model.phase {
            return since.formatted(date: .omitted, time: .shortened)
        }
        return "—"
    }
}

private struct Detail: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).fontWeight(.semibold)
        }
    }
}

private struct PipelineStrip: View {
    let steps: [PipelineStep]

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                PipelineTile(step: step, isLast: index == steps.count - 1)
            }
        }
        .card(padding: 14)
    }
}

private struct PipelineTile: View {
    let step: PipelineStep
    let isLast: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle().fill(step.health.color).frame(width: 10, height: 10)
                Text(step.id).fontWeight(.semibold)
                Spacer()
                if !isLast {
                    Image(systemName: "arrow.right").foregroundStyle(.tertiary)
                }
            }
            Text(step.status)
            Text(step.detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let checks = step.checks {
                Text(checks).font(.caption).monospacedDigit()
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(12)
        .background(step.health.color.opacity(0.08), in: .rect(cornerRadius: 8))
    }
}

private struct WatchdogCard: View {
    @Environment(AppModel.self) private var model
    @AppStorage("watchdogEnabled") private var enabled = true
    @AppStorage("watchdogMinutes") private var minutes = 5

    private var active: Bool { enabled && model.isRunning }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Watchdog").font(.headline)
                Spacer()
                Text(active ? "On" : "Off")
                    .font(.caption.bold())
                    .foregroundStyle(active ? Color.white : Color.primary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(active ? AnyShapeStyle(Color.green) : AnyShapeStyle(.quaternary), in: .capsule)
            }
            Text(description)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            HStack(spacing: 4) {
                let history = model.watchdogHistory
                ForEach(0..<24, id: \.self) { slot in
                    let index = history.count - 24 + slot
                    RoundedRectangle(cornerRadius: 2)
                        .fill(index >= 0 ? AnyShapeStyle(history[index].health.color) : AnyShapeStyle(.quaternary))
                        .frame(height: 20)
                        .help(index >= 0 ? "\(history[index].time.formatted(date: .omitted, time: .shortened)): \(history[index].summary)" : "")
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilitySummary)
            Text("Last \(span), oldest on the left")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .card()
    }

    private var span: String {
        let total = 24 * minutes
        return total % 60 == 0 ? "\(total / 60) hours" : "\(total) minutes"
    }

    private var description: String {
        if !enabled { return "Turned off in Settings › Watchdog." }
        if !model.isRunning { return "Checks YouTube every \(minutes) minutes while streaming." }
        guard let last = model.watchdogHistory.last else {
            return "First check in about \(minutes) minutes."
        }
        return "\(last.time.formatted(date: .omitted, time: .shortened)): \(last.summary)"
    }

    private var accessibilitySummary: String {
        let history = model.watchdogHistory
        guard !history.isEmpty else { return "No checks yet" }
        let bad = history.filter { $0.health == .down }.count
        return "\(history.count) recent checks, \(bad) failed"
    }
}

private struct TodayCard: View {
    let events: [ActivityEvent]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Today").font(.headline)
                Spacer()
                Button("Show full log") {}
                    .buttonStyle(.link)
                    .disabled(true)
            }
            ForEach(events) { event in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(event.time, format: .dateTime.hour().minute())
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 70, alignment: .leading)
                    Circle().fill(event.health.color).frame(width: 8, height: 8)
                    Text(event.message)
                        .textSelection(.enabled)
                }
                .contextMenu {
                    Button("Copy") { copy([event]) }
                    Button("Copy all of today") { copy(events) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    /// Plain text with the time, ready to paste into a message.
    private func copy(_ events: [ActivityEvent]) {
        let text = events.map {
            "\($0.time.formatted(date: .omitted, time: .standard))  \($0.message)"
        }.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

// MARK: - Card style

private struct CardModifier: ViewModifier {
    var padding: CGFloat

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
    }
}

extension View {
    func card(padding: CGFloat = 20) -> some View {
        modifier(CardModifier(padding: padding))
    }
}
