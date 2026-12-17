import Foundation

/// The ffmpeg command that brookcam.sh runs, built as an argument list.
/// These values are fixed on purpose: they are what keeps YouTube from
/// dropping the stream, and the low-res feed keeps faces unrecognisable.
/// The Video settings sheet shows them read-only.
nonisolated struct StreamCommand: Sendable {
    var cameraHost: String
    var cameraUser: String
    var cameraPassword: String
    var streamKey: String

    static let cameraPath = "h264Preview_01_sub"
    static let ingestBase = "rtmp://a.rtmp.youtube.com/live2/"

    var inputURL: String {
        let user = cameraUser.addingPercentEncoding(withAllowedCharacters: .urlUserAllowed) ?? cameraUser
        let pass = cameraPassword.addingPercentEncoding(withAllowedCharacters: .urlPasswordAllowed) ?? cameraPassword
        return "rtsp://\(user):\(pass)@\(cameraHost):554/\(Self.cameraPath)"
    }

    var outputURL: String { Self.ingestBase + streamKey }

    func arguments() -> [String] {
        arguments(input: inputURL, output: outputURL)
    }

    /// What Brookcam runs: the command above, plus a progress report every
    /// 5 s on stdout for the Encoder tile. That only reports; it changes
    /// nothing about the video.
    func streamingArguments() -> [String] {
        ["-progress", "pipe:1", "-stats_period", "5"] + arguments()
    }

    /// The command with the camera password and stream key replaced, safe to
    /// paste into an email or a log.
    var redactedCommandLine: String {
        let input = "rtsp://\(cameraUser):REDACTED@\(cameraHost):554/\(Self.cameraPath)"
        let args = arguments(input: input, output: Self.ingestBase + "REDACTED")
        return (["ffmpeg"] + args).map(Self.shellQuoted).joined(separator: " ")
    }

    /// Removes the camera password and stream key from ffmpeg's output, which
    /// echoes the input URL on every error (like `redact` in lib.sh).
    func redact(_ text: String) -> String {
        var t = text.replacing(/(rtsp:\/\/[^:\/@\s]+):[^@\s]+@/) { "\($0.1):REDACTED@" }
        t = t.replacing(/(rtmp:\/\/\S*\/live2\/)\S+/) { "\($0.1)REDACTED" }
        let encoded = cameraPassword.addingPercentEncoding(withAllowedCharacters: .urlPasswordAllowed)
        for secret in [cameraPassword, encoded ?? "", streamKey] where secret.count >= 3 {
            t = t.replacingOccurrences(of: secret, with: "REDACTED")
        }
        return t
    }

    private func arguments(input: String, output: String) -> [String] {
        [
            "-loglevel", "warning", "-nostats", "-hide_banner",
            // RTSP input: TCP, 5 s socket timeout, tolerate jitter and corrupt frames.
            "-rtsp_transport", "tcp",
            "-rtsp_flags", "prefer_tcp",
            "-timeout", "5000000",
            "-reorder_queue_size", "1024",
            "-fflags", "+genpts+discardcorrupt",
            "-err_detect", "ignore_err",
            "-use_wallclock_as_timestamps", "1",
            "-max_delay", "500000",
            "-analyzeduration", "5000000",
            "-probesize", "5000000",
            // brookcam.sh also had -thread_queue_size 2048 here. ffmpeg 9 made
            // that an output-only option (inputs have their own threads and
            // queues now), and as an input option it stops ffmpeg from starting.
            "-i", input,
            // YouTube requires an audio track, so send silence.
            "-f", "lavfi",
            "-i", "anullsrc=channel_layout=stereo:sample_rate=44100",
            "-map", "0:v:0",
            "-map", "1:a:0",
            // 1440p20, Apple hardware H.264, 9 Mbps CBR, keyframe every 2 s.
            "-vf", "scale=2560:1440:flags=lanczos",
            "-fps_mode", "cfr",
            "-r", "20",
            "-c:v", "h264_videotoolbox",
            "-profile:v", "high",
            "-level", "5.1",
            "-pix_fmt", "yuv420p",
            "-g", "40",
            "-b:v", "9000k",
            "-maxrate", "9000k",
            "-bufsize", "18000k",
            "-realtime", "1",
            "-allow_sw", "0",
            "-c:a", "aac",
            "-b:a", "128k",
            "-ar", "44100",
            "-ac", "2",
            "-af", "aresample=async=1",
            "-f", "flv",
            output,
        ]
    }

    private static func shellQuoted(_ s: String) -> String {
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_./:=+,@"))
        if !s.isEmpty, s.unicodeScalars.allSatisfy(safe.contains) { return s }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
