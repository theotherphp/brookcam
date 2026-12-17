import Foundation

/// ~/Library/Logs/Brookcam/brookcam.log: Today events and ffmpeg's messages,
/// timestamped, with the camera password and stream key already removed.
/// When it passes 50 MB it's kept as brookcam.old.log and a new one starts.
nonisolated enum LogFile {
    static let url: URL = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Logs/Brookcam/brookcam.log")

    private static let queue = DispatchQueue(label: "com.brookcam.Brookcam.logfile")
    private static let limit = 50 * 1024 * 1024
    private nonisolated(unsafe) static var handle: FileHandle?   // only touched on `queue`
    private nonisolated(unsafe) static var size = 0

    static func append(_ line: String) {
        let stamp = Date.now.formatted(.iso8601.dateSeparator(.dash).timeSeparator(.colon)
            .time(includingFractionalSeconds: false).timeZone(separator: .omitted))
        let data = Data("[\(stamp)] \(line)\n".utf8)
        queue.async {
            openIfNeeded()
            if size + data.count > limit { rotate() }
            try? handle?.write(contentsOf: data)
            size += data.count
        }
    }

    private static func openIfNeeded() {
        guard handle == nil else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
        handle = try? FileHandle(forWritingTo: url)
        size = Int((try? handle?.seekToEnd()) ?? 0)
    }

    private static func rotate() {
        try? handle?.close()
        handle = nil
        let old = url.deletingLastPathComponent().appending(path: "brookcam.old.log")
        try? FileManager.default.removeItem(at: old)
        try? FileManager.default.moveItem(at: url, to: old)
        openIfNeeded()
    }
}
