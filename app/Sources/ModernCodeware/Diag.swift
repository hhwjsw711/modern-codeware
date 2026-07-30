import Foundation

/// Appends to a file. os_log produced nothing searchable for this app, and errors
/// surfaced in the top bar get truncated by its width — so when the voice path
/// misbehaves this is the only place with the whole story.
enum Diag {
    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "modern-codeware/samples/voice.log")

    /// One handle for the process lifetime, opened once.
    ///
    /// This used to stat, open, seek, write and close for every single line — on whatever thread
    /// called it, which for the AX walk is the main one, and a walk emits a line per text input.
    /// Slack measured ~24 lines per walk, so ~24 open/close cycles every 1.5s, stacked on top of
    /// the walk itself.
    private static let handle: FileHandle? = {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try? fm.createDirectory(at: url.deletingLastPathComponent(),
                                    withIntermediateDirectories: true)
            fm.createFile(atPath: url.path, contents: nil)
        }
        guard let h = try? FileHandle(forWritingTo: url) else { return nil }
        h.seekToEndOfFile()
        return h
    }()

    /// Serialised off the caller's thread. Logging is diagnostics, not behaviour, so it has no
    /// business adding latency to input handling — the reason this file exists is a stutter that
    /// logging was contributing to.
    private static let queue = DispatchQueue(label: "diag", qos: .utility)

    static func log(_ message: String) {
        let stamp = Date().formatted(date: .omitted, time: .standard)
        let line = "\(stamp)  \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        queue.async { try? handle?.write(contentsOf: data) }
    }
}
