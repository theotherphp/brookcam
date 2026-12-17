import AppKit

/// Where the camera is and how to log in. The address and username live in
/// UserDefaults (set in Settings › Camera); the password in the Keychain.
nonisolated struct CameraConfig: Sendable {
    static let addressKey = "cameraAddress"
    static let userKey = "cameraUser"
    static let defaultUser = "admin"

    var host: String
    var user: String
    var password: String

    static func load() -> CameraConfig {
        let defaults = UserDefaults.standard
        return CameraConfig(
            host: (defaults.string(forKey: addressKey) ?? "").trimmingCharacters(in: .whitespaces),
            user: defaults.string(forKey: userKey) ?? defaultUser,
            password: Keychain.read(.cameraPassword))
    }

    var command: StreamCommand {
        StreamCommand(cameraHost: host, cameraUser: user, cameraPassword: password, streamKey: "")
    }
}

/// Grabs one frame from the camera's low-res feed with the bundled ffmpeg.
/// This is the Test camera button, the main window's snapshot, and the
/// Camera tile's periodic check.
nonisolated enum CameraCheck {
    struct Result: Sendable, Equatable {
        var ok: Bool
        /// One plain-English line: what happened and what to do about it.
        var summary: String
        /// e.g. "640×360 H.264", when the camera sent video.
        var video: String?
        var jpeg: Data?
        var time: Date
    }

    static let snapshotURL: URL = {
        let dir = URL.cachesDirectory.appending(path: "com.brookcam.Brookcam", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "snapshot.jpg")
    }()

    static func run(_ config: CameraConfig) async -> Result {
        guard !config.host.isEmpty else {
            return Result(ok: false, summary: "Set the camera address in Settings › Camera.", time: .now)
        }
        let command = config.command
        try? FileManager.default.removeItem(at: snapshotURL)
        let out: FFmpeg.Output
        do {
            out = try await FFmpeg.run([
                "-hide_banner", "-nostats", "-loglevel", "info",
                "-rtsp_transport", "tcp", "-timeout", "5000000",
                "-i", command.inputURL,
                "-frames:v", "1", "-update", "1", "-c:v", "mjpeg", "-q:v", "3",
                "-y", snapshotURL.path,
            ], timeout: .seconds(20))
        } catch {
            return Result(ok: false, summary: "Brookcam's ffmpeg would not start. Reinstall Brookcam.", time: .now)
        }
        let log = command.redact(out.text)
        let video = videoDescription(in: log)
        if out.status == 0, let jpeg = try? Data(contentsOf: snapshotURL), !jpeg.isEmpty {
            return Result(ok: true, summary: "The camera is sending video (\(video ?? "low-res feed")).",
                          video: video, jpeg: jpeg, time: .now)
        }
        return Result(ok: false, summary: explain(log, timedOut: out.timedOut, host: config.host),
                      video: video, time: .now)
    }

    /// "640×360 H.264" from ffmpeg's "Stream #0:0: Video: h264 (Main), yuv420p(…), 640x360, …".
    private static func videoDescription(in log: String) -> String? {
        guard let line = log.split(separator: "\n").first(where: { $0.contains("Video: ") }),
              let codec = line.split(separator: "Video: ").last?.split(separator: " ").first,
              let size = line.firstMatch(of: #/, (\d{2,5})x(\d{2,5})/#) else { return nil }
        let name = codec.lowercased() == "hevc" ? "H.265" : codec.uppercased().replacingOccurrences(of: "H264", with: "H.264")
        return "\(size.1)×\(size.2) \(name)"
    }

    /// Turns ffmpeg's error output into one line a non-programmer can act on.
    private static func explain(_ log: String, timedOut: Bool, host: String) -> String {
        let text = log.lowercased()
        if text.contains("401") || text.contains("unauthorized") {
            return "The camera rejected the username or password."
        }
        if text.contains("404") || text.contains("not found") {
            return "The camera answered but has no low-res feed (\(StreamCommand.cameraPath))."
        }
        if text.contains("no route to host") {
            return "Can't reach \(host). Check this Mac is on the club network, and that Brookcam is "
                + "turned on in System Settings › Privacy & Security › Local Network."
        }
        if text.contains("connection refused") {
            return "\(host) answered but isn't accepting camera connections. Is this the camera's address?"
        }
        if text.contains("nodename nor servname") || text.contains("could not resolve") {
            return "Can't find a device called \(host). Check the address."
        }
        if timedOut || text.contains("timed out") || text.contains("timeout") {
            return "No answer from \(host). Check the address and that the camera is powered on."
        }
        let last = log.split(separator: "\n").last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
        return "Camera test failed: \(last.map(String.init) ?? "no details from ffmpeg")"
    }
}
