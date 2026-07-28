import Foundation

/// Appends to a file. os_log produced nothing searchable for this app, and errors
/// surfaced in the top bar get truncated by its width — so when the voice path
/// misbehaves this is the only place with the whole story.
enum Diag {
    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "modern-codeware/samples/voice.log")

    static func log(_ message: String) {
        let stamp = Date().formatted(date: .omitted, time: .standard)
        let line = "\(stamp)  \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        if FileManager.default.fileExists(atPath: url.path),
           let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            try? handle.write(contentsOf: data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }
}
