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
        var timedOut = false
    }

    /// Runs ffmpeg to completion and returns its exit status and combined
    /// stdout/stderr. For short jobs only; streaming gets its own supervisor.
    /// Past `timeout` ffmpeg is stopped and `timedOut` is set.
    static func run(_ arguments: [String], timeout: Duration = .seconds(30)) async throws -> Output {
        try await Task.detached {
            let process = Process()
            process.executableURL = url
            process.arguments = arguments
            process.standardInput = FileHandle.nullDevice
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()

            let watchdog = Task.detached {
                try await Task.sleep(for: timeout)
                guard process.isRunning else { return false }
                process.terminate()
                return true
            }
            // Drain the pipe before waiting, or a chatty ffmpeg fills it and blocks.
            let data = try pipe.fileHandleForReading.readToEnd() ?? Data()
            process.waitUntilExit()
            watchdog.cancel()
            let timedOut = (try? await watchdog.value) ?? false
            return Output(status: process.terminationStatus,
                          text: String(decoding: data, as: UTF8.self),
                          timedOut: timedOut)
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

/// A long-running ffmpeg (the stream itself). stderr is delivered line by
/// line; with `-progress pipe:1` on the command line, stdout carries
/// key=value progress blocks, delivered as a dictionary per block.
nonisolated final class FFmpegProcess: @unchecked Sendable {
    private let process = Process()
    private let errPipe = Pipe()
    private let outPipe = Pipe()
    private let onLine: @Sendable (String) -> Void
    private let onProgress: @Sendable ([String: String]) -> Void
    // Guarded by `lock`.
    private let lock = NSLock()
    private var errBuffer = Data()
    private var outBuffer = Data()
    private var progress: [String: String] = [:]
    private var recent: [String] = []

    init(arguments: [String],
         onLine: @escaping @Sendable (String) -> Void,
         onProgress: @escaping @Sendable ([String: String]) -> Void) {
        self.onLine = onLine
        self.onProgress = onProgress
        process.executableURL = FFmpeg.url
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardError = errPipe
        process.standardOutput = outPipe
    }

    var pid: Int32 { process.processIdentifier }

    /// True if ffmpeg ended by a signal (killed), not by exiting.
    var wasSignaled: Bool { !process.isRunning && process.terminationReason == .uncaughtSignal }

    /// The last few stderr lines, to explain why it stopped.
    var lastLines: [String] { lock.withLock { recent } }

    /// Starts ffmpeg and returns its exit status when it ends.
    func run() async -> Int32 {
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] h in self?.received(h.availableData, err: true) }
        outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in self?.received(h.availableData, err: false) }
        return await withCheckedContinuation { cont in
            process.terminationHandler = { [self] p in
                errPipe.fileHandleForReading.readabilityHandler = nil
                outPipe.fileHandleForReading.readabilityHandler = nil
                received(errPipe.fileHandleForReading.readDataToEndOfFile(), err: true)
                received(Data("\n".utf8), err: true)
                cont.resume(returning: p.terminationStatus)
            }
            do { try process.run() } catch {
                process.terminationHandler = nil
                onLine("could not start ffmpeg: \(error.localizedDescription)")
                cont.resume(returning: -1)
            }
        }
    }

    /// Asks ffmpeg to finish cleanly (like Ctrl-C), forcing it if it won't.
    func stop() {
        guard process.isRunning else { return }
        process.interrupt()
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.process.isRunning else { return }
            self.process.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
                if self.process.isRunning { kill(pid, SIGKILL) }
            }
        }
    }

    /// For quitting: stop and wait up to `seconds` for ffmpeg to exit.
    func stopAndWait(seconds: Double) {
        stop()
        let deadline = Date.now.addingTimeInterval(seconds)
        while process.isRunning, Date.now < deadline { usleep(50_000) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }

    private func received(_ data: Data, err: Bool) {
        guard !data.isEmpty else { return }
        var lines: [String] = []
        var blocks: [[String: String]] = []
        lock.withLock {
            if err { errBuffer += data } else { outBuffer += data }
            while true {
                let buffer = err ? errBuffer : outBuffer
                guard let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) else { break }
                let line = String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let rest = buffer[buffer.index(after: newline)...]
                if err { errBuffer = Data(rest) } else { outBuffer = Data(rest) }
                guard !line.isEmpty else { continue }
                if err {
                    lines.append(line)
                    recent.append(line)
                    if recent.count > 20 { recent.removeFirst(recent.count - 20) }
                } else if let eq = line.firstIndex(of: "=") {
                    let key = String(line[..<eq]), value = String(line[line.index(after: eq)...])
                    progress[key] = value
                    if key == "progress" {
                        blocks.append(progress)
                        progress = [:]
                    }
                }
            }
        }
        lines.forEach(onLine)
        blocks.forEach(onProgress)
    }
}
