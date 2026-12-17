import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            CameraSettings()
                .tabItem { Label("Camera", systemImage: "video") }
            YouTubeSettings()
                .tabItem { Label("YouTube", systemImage: "play.rectangle") }
            WatchdogSettings()
                .tabItem { Label("Watchdog", systemImage: "checkmark.shield") }
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
        }
        .frame(width: 640, height: 520)
    }
}

// MARK: - Camera

private struct CameraSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(CameraConfig.addressKey) private var address = ""
    @AppStorage(CameraConfig.userKey) private var user = CameraConfig.defaultUser
    @State private var password = Keychain.read(.cameraPassword)
    @State private var passwordSaved = true
    @State private var showVideoSettings = false

    var body: some View {
        Form {
            Section {
                TextField("Address", text: $address, prompt: Text("192.168.1.50"))
                TextField("Username", text: $user)
                SecureField("Password", text: $password)
                    .onChange(of: password) { _, new in
                        passwordSaved = Keychain.write(new, for: .cameraPassword)
                    }
            } footer: {
                Text(passwordSaved ? "The password is kept in the Keychain."
                                   : "Couldn't save the password in the Keychain.")
                    .foregroundStyle(passwordSaved ? Color.secondary : Color.red)
            }
            Section {
                LabeledContent("Video settings") {
                    HStack {
                        Text("Low-res feed → 1440p · 20 fps · 9 Mbps")
                            .foregroundStyle(.secondary)
                        Button("Show details…") { showVideoSettings = true }
                    }
                }
            }
            Section {
                HStack(spacing: 12) {
                    Button("Test camera") {
                        Task { await model.checkCamera() }
                    }
                    .disabled(model.isCheckingCamera || address.isEmpty)
                    if model.isCheckingCamera {
                        ProgressView().controlSize(.small)
                        Text("Getting one frame from the camera…")
                            .foregroundStyle(.secondary)
                    } else if let check = model.lastCameraCheck {
                        Image(systemName: check.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                            .foregroundStyle(check.ok ? Color.green : Color.red)
                        Text(check.summary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("Grabs one frame from the camera.")
                            .foregroundStyle(.secondary)
                    }
                }
                if let check = model.lastCameraCheck, check.ok, let snapshot = model.snapshot {
                    Image(nsImage: snapshot)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxHeight: 160)
                        .clipShape(.rect(cornerRadius: 6))
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showVideoSettings) {
            VideoSettingsSheet(command: StreamCommand(
                cameraHost: address.isEmpty ? "CAMERA" : address,
                cameraUser: user, cameraPassword: "", streamKey: ""))
        }
    }
}

private struct VideoSettingsSheet: View {
    let command: StreamCommand
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Video settings").font(.title3.bold())
            Text("These are tuned so YouTube keeps the stream up, and can't be changed here.")
                .foregroundStyle(.secondary)
            Form {
                LabeledContent("Camera feed", value: "Low res only: 640×360 H.264 over RTSP/TCP. Full res is not offered, to spare the Mac and so faces can't be made out.")
                LabeledContent("Sent to YouTube", value: "2560×1440, scaled up (Lanczos)")
                LabeledContent("Frame rate", value: "20 fps, constant")
                LabeledContent("Video encoder", value: "Apple hardware H.264 (VideoToolbox), High profile, level 5.1")
                LabeledContent("Bitrate", value: "9 Mbps constant, keyframe every 2 s")
                LabeledContent("Audio", value: "Silent track, AAC stereo 128 kbps, 44.1 kHz (YouTube requires audio)")
                LabeledContent("Output", value: "FLV over RTMP to a.rtmp.youtube.com")
                LabeledContent("ffmpeg", value: "Built into Brookcam (LGPL build)")
            }
            .formStyle(.grouped)
            HStack {
                Button("Copy ffmpeg command") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(command.redactedCommandLine, forType: .string)
                }
                Text("Password and stream key left out")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560, height: 520)
    }
}

// MARK: - YouTube

private struct YouTubeSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage("broadcastTitle") private var title = "Brookcam - {date}"
    @AppStorage("broadcastPrivacy") private var privacy = "public"
    @AppStorage("youtubeStreamID") private var streamID = ""
    @AppStorage("keepEmbedding") private var keepEmbedding = true
    @AppStorage("keepDays") private var keepDays = 7
    @State private var streams: [LiveStream] = []
    @State private var streamsError: String?
    @State private var signInError: String?
    @State private var confirmSignOut = false

    var body: some View {
        Form {
            Section {
                account
                if let signInError {
                    Text(signInError).foregroundStyle(.red).textSelection(.enabled)
                }
            } header: {
                Text("YouTube account")
            }
            Section {
                TextField("Title", text: $title)
                Picker("Privacy", selection: $privacy) {
                    Text("Public").tag("public")
                    Text("Unlisted").tag("unlisted")
                }
                Picker("Stream key", selection: $streamID) {
                    if !streams.contains(where: { $0.id == streamID }) {
                        Text(model.auth.isSignedIn ? (streamsError == nil ? "Loading…" : "Couldn't load") : "Sign in first")
                            .tag(streamID)
                    }
                    ForEach(streams) { stream in
                        Text("\(stream.snippet?.title ?? stream.id) (key ending …\(String((stream.key ?? "").suffix(4))))")
                            .tag(stream.id)
                    }
                }
                .disabled(streams.isEmpty)
                .onChange(of: streamID) { saveStreamKey() }
            } header: {
                Text("Broadcast")
            } footer: {
                if let streamsError {
                    Text(streamsError).foregroundStyle(.red)
                } else {
                    Text("{date} becomes today's date, like “Wed Dec 17, 2026”.").foregroundStyle(.secondary)
                }
            }
            Section("Housekeeping") {
                Toggle("Keep allowing embedding", isOn: $keepEmbedding)
                Stepper(value: $keepDays, in: 1...60) {
                    Text("Delete finished broadcasts after \(keepDays) days")
                }
            }
            Section {
                Button("Open YouTube Studio") {
                    NSWorkspace.shared.open(URL(string: "https://studio.youtube.com")!)
                }
            }
        }
        .formStyle(.grouped)
        .task(id: model.auth.state) { await loadStreams() }
        .confirmationDialog("Sign out of YouTube on this Mac?", isPresented: $confirmSignOut) {
            Button("Sign Out", role: .destructive) { model.signOut() }
        } message: {
            Text("Brookcam won't be able to start broadcasts until you sign in again. Other computers that use the same YouTube account aren't affected.")
        }
    }

    @ViewBuilder private var account: some View {
        HStack {
            switch model.auth.state {
            case .signedOut:
                Text("Not signed in").foregroundStyle(.secondary)
                Spacer()
                Button("Sign in with Google") { signIn() }
                    .disabled(GoogleClient.current == nil)
                    .help(GoogleClient.current == nil ? GoogleAuthError.noClient.localizedDescription : "")
            case .signingIn:
                ProgressView().controlSize(.small)
                Text("Finish signing in in your browser…")
                Spacer()
                Button("Cancel") { model.auth.cancelSignIn() }
            case .signedIn(let channel):
                Label(channel, systemImage: "person.crop.circle.fill")
                Spacer()
                Button("Sign Out…") { confirmSignOut = true }
            case .expired:
                Label("Sign-in stopped working", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Spacer()
                Button("Sign in again") { signIn() }
            }
        }
    }

    private func signIn() {
        signInError = nil
        Task {
            do { try await model.signIn() } catch GoogleAuthError.cancelled {
                // The person pressed Cancel; nothing to report.
            } catch {
                signInError = error.localizedDescription
            }
        }
    }

    private func loadStreams() async {
        streamsError = nil
        guard model.auth.isSignedIn else { streams = []; return }
        do {
            streams = try await model.youtube.liveStreams()
            if streams.isEmpty {
                streamsError = "This channel has no stream keys. Create one in YouTube Studio."
            } else if !streams.contains(where: { $0.id == streamID }) {
                // Like create-broadcast.sh: the stream with the saved key, else the first.
                let saved = Keychain.read(.streamKey)
                streamID = (streams.first { $0.key == saved } ?? streams[0]).id
            }
            saveStreamKey()
        } catch {
            streamsError = "Couldn't load stream keys: \(error.localizedDescription)"
        }
    }

    /// The key is kept so ffmpeg can still connect if the API is down.
    private func saveStreamKey() {
        if let key = streams.first(where: { $0.id == streamID })?.key {
            Keychain.write(key, for: .streamKey)
        }
    }
}

// MARK: - Watchdog

private struct WatchdogSettings: View {
    @AppStorage("watchdogEnabled") private var enabled = true
    @AppStorage("watchdogMinutes") private var minutes = 5
    @AppStorage("downWhenNotLive") private var downWhenNotLive = true
    @AppStorage("downWhenNoData") private var downWhenNoData = true
    @AppStorage("downWhenEmbedOff") private var downWhenEmbedOff = true
    @AppStorage("restartWhenDown") private var restartWhenDown = true
    @AppStorage("alertAfter") private var alertAfter = 3
    @AppStorage("notifyRecovered") private var notifyRecovered = true
    @AppStorage("notifyMacRestart") private var notifyMacRestart = false
    @AppStorage("notifySignIn") private var notifySignIn = true
    @State private var pushoverToken = Keychain.read(.pushoverToken)
    @State private var pushoverUser = Keychain.read(.pushoverUser)
    @State private var testResult: (ok: Bool, text: String)?
    @State private var sendingTest = false

    var body: some View {
        Form {
            Section("Checking") {
                Toggle("Watch the stream", isOn: $enabled)
                Picker("Check every", selection: $minutes) {
                    ForEach([1, 2, 5, 10, 15], id: \.self) { Text("\($0) minutes").tag($0) }
                }
                Toggle("Down when YouTube says the channel is not live", isOn: $downWhenNotLive)
                Toggle("Down when stream health is “no data”", isOn: $downWhenNoData)
                Toggle("Down when embedding got turned off", isOn: $downWhenEmbedOff)
            }
            Section("When it's down") {
                Toggle("Restart the stream right away", isOn: $restartWhenDown)
                Stepper(value: $alertAfter, in: 1...12) {
                    Text("Send an alert after \(alertAfter) failed checks")
                }
            }
            Section("Pushover alerts") {
                SecureField("App token", text: $pushoverToken)
                    .onChange(of: pushoverToken) { _, new in Keychain.write(new, for: .pushoverToken) }
                SecureField("User or group key", text: $pushoverUser)
                    .onChange(of: pushoverUser) { _, new in Keychain.write(new, for: .pushoverUser) }
                Toggle("Also tell me when the stream comes back", isOn: $notifyRecovered)
                Toggle("Also tell me when the Mac restarts", isOn: $notifyMacRestart)
                Toggle("Also tell me when YouTube sign-in stops working", isOn: $notifySignIn)
                HStack {
                    Button("Send test alert") {
                        sendingTest = true
                        Task {
                            do {
                                try await Pushover.send("Test alert from Brookcam. Alerts are working.")
                                testResult = (true, "Sent. It should arrive on your phone in a few seconds.")
                            } catch {
                                testResult = (false, error.localizedDescription)
                            }
                            sendingTest = false
                        }
                    }
                    .disabled(sendingTest || pushoverToken.isEmpty || pushoverUser.isEmpty)
                    if sendingTest { ProgressView().controlSize(.small) }
                    if let testResult {
                        Text(testResult.text)
                            .foregroundStyle(testResult.ok ? Color.secondary : Color.red)
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - General

private struct GeneralSettings: View {
    @AppStorage("startStreamingOnOpen") private var startStreamingOnOpen = true
    @State private var showRecent = false
    @Environment(AppModel.self) private var model
    @State private var copiedReport = false

    var body: some View {
        Form {
            Section("Startup") {
                LoginItemRow()
                Toggle("Start streaming when Brookcam opens", isOn: $startStreamingOnOpen)
                AutoLoginRow()
            }
            Section {
                Button("Show log in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([LogFile.url])
                }
                HStack {
                    Button("Copy diagnostic report") {
                        Task {
                            let report = await model.diagnosticReport()
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(report, forType: .string)
                            copiedReport = true
                        }
                    }
                    if copiedReport {
                        Text("Copied. Passwords and keys are left out.").foregroundStyle(.secondary)
                    }
                }
                Button("Check recent broadcasts…") { showRecent = true }
            } header: {
                Text("Troubleshooting")
            } footer: {
                Text("The log is in ~/Library/Logs/Brookcam. Passwords and the stream key are never written to it.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showRecent) { RecentBroadcastsSheet() }
    }
}
