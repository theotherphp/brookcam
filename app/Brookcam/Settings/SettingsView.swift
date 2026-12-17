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
    @AppStorage("broadcastTitle") private var title = "Brookcam - {date}"
    @AppStorage("broadcastPrivacy") private var privacy = "public"
    @AppStorage("keepEmbedding") private var keepEmbedding = true
    @AppStorage("keepDays") private var keepDays = 7

    var body: some View {
        Form {
            Section("YouTube account") {
                HStack {
                    Text("Not signed in").foregroundStyle(.secondary)
                    Spacer()
                    Button("Sign in with Google") {}
                        .disabled(true)
                        .help("Arrives in step 4")
                }
            }
            Section("Broadcast") {
                TextField("Title", text: $title)
                Picker("Privacy", selection: $privacy) {
                    Text("Public").tag("public")
                    Text("Unlisted").tag("unlisted")
                }
                Picker("Stream key", selection: .constant("")) {
                    Text("Sign in first").tag("")
                }
                .disabled(true)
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
    // Not saved yet: these go in the Keychain in step 6.
    @State private var pushoverToken = ""
    @State private var pushoverUser = ""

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
                SecureField("User or group key", text: $pushoverUser)
                Toggle("Also tell me when the stream comes back", isOn: $notifyRecovered)
                Toggle("Also tell me when the Mac restarts", isOn: $notifyMacRestart)
                Toggle("Also tell me when YouTube sign-in stops working", isOn: $notifySignIn)
                Button("Send test alert") {}
                    .disabled(true)
                    .help("Arrives in step 6")
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - General

private struct GeneralSettings: View {
    @AppStorage("startStreamingOnOpen") private var startStreamingOnOpen = true

    var body: some View {
        Form {
            Section("Startup") {
                LoginItemRow()
                Toggle("Start streaming when Brookcam opens", isOn: $startStreamingOnOpen)
                AutoLoginRow()
            }
            Section {
                Button("Show log in Finder") {}.disabled(true)
                Button("Copy diagnostic report") {}.disabled(true)
                Button("Check recent broadcasts…") {}.disabled(true)
            } header: {
                Text("Troubleshooting")
            } footer: {
                Text("The full log keeps 30 days. Passwords and the stream key are never written to it.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
