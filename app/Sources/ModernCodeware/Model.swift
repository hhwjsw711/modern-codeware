import Foundation
import Observation

/// One Claude Code session, as reported by `listSessions()` in the sidecar.
struct Session: Identifiable, Decodable, Hashable {
    let sessionId: String
    let summary: String
    let lastModified: Double
    let cwd: String

    var id: String { sessionId }
    var title: String { summary.isEmpty ? "Untitled session" : summary }
    var project: String {
        let name = URL(fileURLWithPath: cwd).lastPathComponent
        return name.isEmpty ? "—" : name
    }
    var modified: Date { Date(timeIntervalSince1970: lastModified / 1000) }

    /// Recency only. Live run state ("running", "needs you") requires the
    /// streaming integration — deliberately not faked here.
    var isRecent: Bool { Date().timeIntervalSince(modified) < 600 }

    var relative: String {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f.localizedString(for: modified, relativeTo: Date())
    }
}

enum Section: String, CaseIterable, Identifiable {
    case home, agents, slack, github, browser
    var id: String { rawValue }
    var label: String {
        switch self {
        case .home: "Home"; case .agents: "Agents"; case .slack: "Slack"
        case .github: "GitHub"; case .browser: "Browser"
        }
    }
    var symbol: String {
        switch self {
        case .home: "house"; case .agents: "square.stack.3d.up"
        case .slack: "bubble.left.and.bubble.right"
        case .github: "arrow.triangle.branch"; case .browser: "globe"
        }
    }
    var badge: Int? {
        switch self { case .home: 3; case .slack: 3; case .github: 2; default: nil }
    }
}

@Observable
@MainActor
final class AppModel {
    var sessions: [Session] = []
    var focused = 0
    var section: Section = .agents
    var loadError: String?
    var padConnected = false

    var current: Session? { sessions.indices.contains(focused) ? sessions[focused] : nil }

    func move(_ delta: Int) {
        guard !sessions.isEmpty else { return }
        focused = min(max(focused + delta, 0), sessions.count - 1)
    }

    func cycleSection(_ delta: Int) {
        let all = Section.allCases
        guard let i = all.firstIndex(of: section) else { return }
        section = all[(i + delta + all.count) % all.count]
    }

    /// Spawns the Node sidecar and decodes its JSON. The sidecar owns the SDK
    /// because the Agent SDK is TS/Python only — Swift never touches auth.
    func load() async {
        guard let script = Bundle.main.url(forResource: "sessions", withExtension: "mjs")
                ?? Bundle.main.resourceURL?.appending(path: "sidecar/sessions.mjs") else {
            loadError = "sidecar not found in bundle"; return
        }
        do {
            let data = try await Self.run(script: script)
            sessions = try JSONDecoder().decode([Session].self, from: data)
            loadError = sessions.isEmpty ? "no sessions found" : nil
        } catch {
            loadError = error.localizedDescription
        }
    }

    /// Resolved once per launch.
    ///
    /// Apps launched by LaunchServices inherit a minimal PATH that excludes
    /// homebrew, Volta, nvm and asdf — so `/usr/bin/env node` fails even though
    /// it works in a terminal. Asking the login shell where node lives handles
    /// every version manager without hardcoding a path.
    static let nodePath: String? = {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", "command -v node"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        // A login shell may print banners; the path is the last non-empty line.
        let line = String(decoding: data, as: UTF8.self)
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .last { !$0.isEmpty }
        guard let line, FileManager.default.isExecutableFile(atPath: line) else { return nil }
        return line
    }()

    private static func run(script: URL) async throws -> Data {
        guard let node = nodePath else {
            throw NSError(domain: "sidecar", code: 2, userInfo: [
                NSLocalizedDescriptionKey:
                    "Could not find node on your login shell PATH. Install Node 22+ and relaunch."
            ])
        }
        return try await withCheckedThrowingContinuation { cont in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: node)
            p.arguments = [script.path]
            p.currentDirectoryURL = script.deletingLastPathComponent()
            let out = Pipe(), err = Pipe()
            p.standardOutput = out; p.standardError = err
            p.terminationHandler = { proc in
                let d = out.fileHandleForReading.readDataToEndOfFile()
                if proc.terminationStatus == 0, !d.isEmpty {
                    cont.resume(returning: d)
                } else {
                    let e = String(decoding: err.fileHandleForReading.readDataToEndOfFile(),
                                   as: UTF8.self)
                    cont.resume(throwing: NSError(domain: "sidecar", code: 1,
                        userInfo: [NSLocalizedDescriptionKey: e.isEmpty ? "sidecar failed" : e]))
                }
            }
            do { try p.run() } catch { cont.resume(throwing: error) }
        }
    }
}
