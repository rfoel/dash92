import Foundation

/// Persistent on-device log, one file per app session in Documents/logs/.
/// Every line is flushed immediately, and crash handlers append the reason +
/// stack trace before the process dies.
final class DebugLog: @unchecked Sendable {
    static let shared = DebugLog()

    let logsDir: URL
    let fileURL: URL          // current session's file
    private let queue = DispatchQueue(label: "net.eg.debuglog")
    private var handle: FileHandle?
    // Background relaunches open a session each; keep enough to reach S3.
    private let keepSessions = 60

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    private static let fileNameFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH-mm-ss"
        return f
    }()

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        logsDir = docs.appendingPathComponent("logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)

        // Migrate away from the old single ever-growing file.
        try? FileManager.default.removeItem(at: docs.appendingPathComponent("debug.log"))

        fileURL = logsDir.appendingPathComponent(
            "log \(Self.fileNameFormatter.string(from: Date())).log")
        FileManager.default.createFile(atPath: fileURL.path, contents: nil)
        handle = try? FileHandle(forWritingTo: fileURL)

        prune()
    }

    func log(_ message: String) {
        queue.async { self.write(message) }
    }

    /// Synchronous write for crash handlers — no queue hop, flushes before return.
    func logSync(_ message: String) {
        write(message)
    }

    private func write(_ message: String) {
        let line = "\(Self.timeFormatter.string(from: Date())) \(message)\n"
        if let data = line.data(using: .utf8) {
            try? handle?.write(contentsOf: data)
            try? handle?.synchronize()
        }
    }

    /// All session files, newest first.
    func sessionFiles() -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: logsDir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.filter { $0.pathExtension == "log" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    func deleteSession(_ url: URL) {
        guard url.lastPathComponent != fileURL.lastPathComponent else { return }
        try? FileManager.default.removeItem(at: url)
    }

    func clearCurrent() {
        queue.sync {
            try? handle?.truncate(atOffset: 0)
        }
    }

    /// Reads a chunk of `length` bytes ending `offsetFromEnd` bytes before EOF,
    /// snapped to line boundaries. Returns the lines and the new offset for the
    /// next (older) chunk, or nil offset when the file start was reached.
    func readChunk(of url: URL, offsetFromEnd: Int, length: Int) -> (lines: [String], nextOffset: Int?) {
        guard let h = try? FileHandle(forReadingFrom: url),
              let size = try? h.seekToEnd() else { return ([], nil) }
        defer { try? h.close() }

        let end = max(0, Int(size) - offsetFromEnd)
        let start = max(0, end - length)
        guard end > start else { return ([], nil) }

        try? h.seek(toOffset: UInt64(start))
        guard let data = try? h.read(upToCount: end - start),
              var text = String(data: data, encoding: .utf8) else { return ([], nil) }

        var consumed = end - start
        if start > 0, let firstNewline = text.firstIndex(of: "\n") {
            // Drop the partial first line; it belongs to the previous chunk.
            consumed -= text.distance(from: text.startIndex, to: firstNewline) + 1
            text = String(text[text.index(after: firstNewline)...])
        }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        let nextOffset = start > 0 ? offsetFromEnd + consumed : nil
        return (lines, nextOffset)
    }

    private func prune() {
        let files = sessionFiles()
        guard files.count > keepSessions else { return }
        for url in files.dropFirst(keepSessions) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Installs uncaught-exception and fatal-signal handlers. Swift runtime
    /// traps (index out of range, force unwrap, etc.) arrive as SIGTRAP/SIGABRT.
    static func installCrashHandlers() {
        NSSetUncaughtExceptionHandler { ex in
            DebugLog.shared.logSync(
                "CRASH NSException \(ex.name.rawValue): \(ex.reason ?? "?")\n"
                + ex.callStackSymbols.joined(separator: "\n")
            )
        }
        for sig in [SIGABRT, SIGILL, SIGSEGV, SIGBUS, SIGTRAP, SIGFPE] {
            signal(sig) { s in
                DebugLog.shared.logSync(
                    "CRASH signal \(s)\n" + Thread.callStackSymbols.joined(separator: "\n")
                )
                exit(s)
            }
        }
    }
}
