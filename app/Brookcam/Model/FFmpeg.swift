import Foundation

/// The ffmpeg helper bundled at Contents/Helpers/ffmpeg (built by
/// build-ffmpeg.sh, copied and signed by the "Embed ffmpeg" build phase).
/// Because Brookcam launches it, macOS attributes its network use, including
/// the Local Network permission, to Brookcam rather than to ffmpeg.
nonisolated enum FFmpeg {
    static let url = Bundle.main.bundleURL.appending(path: "Contents/Helpers/ffmpeg")

    struct Output: Sendable {
        var status: Int32
        var text: String
    }

    /// Runs ffmpeg to completion and returns its exit status and combined
    /// stdout/stderr. For short jobs only; streaming gets its own supervisor.
    static func run(_ arguments: [String]) async throws -> Output {
        try await Task.detached {
            let process = Process()
            process.executableURL = url
            process.arguments = arguments
            process.standardInput = FileHandle.nullDevice
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            // Drain the pipe before waiting, or a chatty ffmpeg fills it and blocks.
            let data = try pipe.fileHandleForReading.readToEnd() ?? Data()
            process.waitUntilExit()
            return Output(status: process.terminationStatus,
                          text: String(decoding: data, as: UTF8.self))
        }.value
    }

    /// "9.1", or nil if the helper is missing or will not run.
    static func version() async -> String? {
        guard let out = try? await run(["-hide_banner", "-version"]), out.status == 0,
              let first = out.text.split(separator: "\n").first else { return nil }
        let words = first.split(separator: " ")
        guard words.count >= 3, words[0] == "ffmpeg", words[1] == "version" else { return nil }
        return String(words[2])
    }
}
