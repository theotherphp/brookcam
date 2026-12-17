import SwiftUI

/// General › Check recent broadcasts…: the read-only check-embed.sh report,
/// plus what the next cleanup would delete. Changes nothing on YouTube.
struct RecentBroadcastsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage("broadcastTitle") private var template = "Brookcam - {date}"
    @AppStorage("keepDays") private var keepDays = 7
    @State private var rows: [YouTubeAPI.Recent] = []
    @State private var cleanup: YouTubeAPI.Cleanup?
    @State private var error: String?
    @State private var loading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Recent broadcasts").font(.title3.bold())
            Text("The latest broadcasts on the channel and the settings that decide whether they can be embedded. This only reads from YouTube.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Group {
                if loading {
                    ProgressView("Asking YouTube…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let error {
                    Text(error).foregroundStyle(.red).textSelection(.enabled)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Table(rows) {
                        TableColumn("Title") { Text($0.broadcast.title) }
                            .width(min: 160, ideal: 220)
                        TableColumn("Started") { row in
                            Text(row.started?.formatted(date: .abbreviated, time: .shortened) ?? "—")
                        }
                        .width(min: 110, ideal: 140)
                        TableColumn("State") { Text($0.broadcast.status?.lifeCycleStatus ?? "—") }
                            .width(min: 60, ideal: 70)
                        TableColumn("Privacy") { Text($0.broadcast.status?.privacyStatus ?? "—") }
                            .width(min: 60, ideal: 70)
                        TableColumn("Embeddable") { row in
                            YesNo(value: row.embeddable, good: true)
                        }
                        .width(min: 70, ideal: 80)
                        TableColumn("Made for kids") { YesNo(value: $0.madeForKids, good: false) }
                            .width(min: 70, ideal: 85)
                        TableColumn("Age-restricted") { YesNo(value: $0.ageRestricted, good: false) }
                            .width(min: 70, ideal: 90)
                    }
                }
            }
            .frame(minHeight: 260)

            if let cleanup {
                Text(cleanup.due.isEmpty
                     ? "No finished broadcasts are older than \(keepDays) days."
                     : "\(cleanup.due.count) finished broadcast\(cleanup.due.count == 1 ? " is" : "s are") older than \(keepDays) days and will be deleted the next time streaming starts.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Button("Copy as text") { copy() }.disabled(rows.isEmpty)
                Button("Refresh") { Task { await load() } }.disabled(loading)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 860, height: 520)
        .task { await load() }
    }

    private func load() async {
        loading = true
        error = nil
        defer { loading = false }
        guard model.auth.isSignedIn else {
            error = "Sign in under Settings › YouTube first."
            return
        }
        do {
            rows = try await model.youtube.recentBroadcasts()
            cleanup = try await model.youtube.cleanUp(
                prefix: YouTubeAPI.cleanupPrefix(for: template), keepDays: keepDays, dryRun: true)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func copy() {
        func yn(_ b: Bool?) -> String { b.map { $0 ? "yes" : "no" } ?? "?" }
        var lines = ["id\ttitle\tstarted\tstate\tprivacy\tembeddable\tkids\tage-restricted"]
        for r in rows {
            lines.append([r.id, r.broadcast.title,
                          r.started?.formatted(.iso8601) ?? "",
                          r.broadcast.status?.lifeCycleStatus ?? "",
                          r.broadcast.status?.privacyStatus ?? "",
                          yn(r.embeddable), yn(r.madeForKids), yn(r.ageRestricted)].joined(separator: "\t"))
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
    }
}

/// Yes/No, in red when it's the value that breaks embedding.
private struct YesNo: View {
    let value: Bool?
    let good: Bool

    var body: some View {
        if let value {
            Text(value ? "Yes" : "No")
                .foregroundStyle(value == good ? Color.primary : Color.red)
                .fontWeight(value == good ? .regular : .semibold)
        } else {
            Text("—").foregroundStyle(.secondary)
        }
    }
}
