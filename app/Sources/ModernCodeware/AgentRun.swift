import AppKit
import Observation

/// One line of a live agent run, as the couch sees it.
struct AgentEvent: Identifiable {
    enum Kind { case text, tool, denied, error }
    let id = UUID()
    let kind: Kind
    let title: String     // tool name, or "" for prose
    let body: String
}

/// Runs a spoken task through the user's own Claude Code and streams what it does.
///
/// The work happens in the `agent.mjs` sidecar, which drives the `claude` CLI; this side
/// spawns it, feeds the task on stdin, and reads its one-JSON-per-line output *incrementally*
/// — the difference from every other sidecar call, which buffers to completion. A run that
/// takes a minute has to show its work as it happens, not in one dump at the end.
@Observable
@MainActor
final class AgentRun {
    private(set) var events: [AgentEvent] = []
    private(set) var running = false
    private(set) var finished = false
    private(set) var ok = false
    /// What the run is doing, for the header: the task, then a closing summary.
    private(set) var title = ""

    /// The session the CLI reported for the last run, and the directory it ran in. Threaded
    /// into the next command so LT is one continuous conversation, not a fresh session each
    /// time — deliberately NOT cleared between runs, only when a new chat is started.
    private(set) var lastSessionId: String?
    private(set) var lastCwd: String?

    /// The agent's final message — the last thing it said, which is the answer worth showing.
    /// The tool calls and intermediate chatter are not surfaced: what changed, in one place.
    var responseText: String {
        if let text = events.last(where: { $0.kind == .text })?.body, !text.isEmpty { return text }
        if let err = events.last(where: { $0.kind == .error })?.body { return err }
        return ok ? "Done." : "No response."
    }

    private var process: Process?
    private var currentCwd = ""
    private var lineBuffer = Data()

    static let claudePath: String? = AppModel.loginShellPath(of: "claude")

    /// The environment the CLI needs, which a GUI launch does not provide.
    ///
    /// `claude` keeps its OAuth token in the login keychain, and reaching it requires the
    /// process to be identified as the user — `USER`/`LOGNAME`. A Finder/`open` launch
    /// strips those (and PATH down to /usr/bin:/bin), so the CLI saw itself as logged out and
    /// the run died with "Please run /login" — measured, the exact cause of the silent
    /// spinner-then-nothing. Rebuilt from `NSUserName`/`NSHomeDirectory` so it holds however
    /// the app was started, with Homebrew on PATH for anything the agent shells out to.
    static var childEnvironment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = NSHomeDirectory()
        env["USER"] = NSUserName()
        env["LOGNAME"] = NSUserName()
        if env["SHELL"] == nil { env["SHELL"] = "/bin/zsh" }
        let base = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + base
        return env
    }

    /// Start a task in `cwd`, optionally resuming `sessionId`. No-op if one is already
    /// running — a single couch drives one agent at a time.
    func start(prompt: String, cwd: String, sessionId: String?,
               uiPort: UInt16 = 0, uiToken: String = "", holdCommits: Bool = false) {
        guard !running else { return }
        guard let node = AppModel.nodePath else {
            fail("node not found on PATH"); return
        }
        guard let claude = Self.claudePath else {
            fail("claude CLI not found — install it and run claude login"); return
        }
        guard let script = Bundle.main.resourceURL?.appending(path: "sidecar/agent.mjs") else {
            fail("agent sidecar missing from bundle"); return
        }

        events = []
        finished = false
        ok = false
        title = prompt
        running = true
        currentCwd = cwd
        Diag.log("agent: start in \(cwd)\(sessionId.map { " resume \($0)" } ?? "")")

        // uiPort/uiToken are the agent's hands on other apps. A zero port means the control
        // server never came up, and the sidecar then omits the UI section from its prompt
        // rather than advertising a tool that cannot be called — describing capabilities that
        // do not exist is how a model ends up reporting work it never did.
        let payload: [String: Any] = [
            "prompt": prompt, "cwd": cwd, "claudePath": claude,
            "sessionId": sessionId as Any,
            "uiPort": Int(uiPort), "uiToken": uiToken, "holdCommits": holdCommits,
        ].compactMapValues { $0 is NSNull ? nil : $0 }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: node)
        p.arguments = [script.path]
        p.currentDirectoryURL = script.deletingLastPathComponent()
        p.environment = Self.childEnvironment
        let out = Pipe(), inPipe = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardInput = inPipe
        p.standardError = err

        // Incremental reads: each chunk may hold several lines or a partial one, so buffer
        // and only parse up to the last newline. Hops to the main actor because the model
        // and its observers live there.
        out.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { return }
            Task { @MainActor in self?.ingest(chunk) }
        }
        p.terminationHandler = { [weak self] proc in
            let errText = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            Task { @MainActor in self?.ended(status: proc.terminationStatus, err: errText) }
        }

        process = p
        do {
            try p.run()
            if let data = try? JSONSerialization.data(withJSONObject: payload) {
                inPipe.fileHandleForWriting.write(data)
            }
            inPipe.fileHandleForWriting.closeFile()
        } catch {
            fail(error.localizedDescription)
        }
    }

    /// Ⓑ. Terminating the node process carries SIGTERM to the CLI, so the agent actually
    /// stops rather than finishing its turn unseen.
    func cancel() {
        guard running else { return }
        Diag.log("agent: cancelled")
        process?.terminate()
    }

    /// Clear a finished run off the screen. Only when nothing is in flight.
    func dismiss() {
        guard !running else { return }
        events = []
        finished = false
        title = ""
    }

    private func ingest(_ chunk: Data) {
        lineBuffer.append(chunk)
        while let nl = lineBuffer.firstIndex(of: 0x0A) {
            let line = lineBuffer[lineBuffer.startIndex..<nl]
            lineBuffer.removeSubrange(lineBuffer.startIndex...nl)
            guard !line.isEmpty,
                  let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any]
            else { continue }
            handle(obj)
        }
    }

    private func handle(_ obj: [String: Any]) {
        switch obj["type"] as? String {
        case "text":
            append(.text, "", (obj["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
        case "tool":
            append(.tool, obj["name"] as? String ?? "tool", obj["input"] as? String ?? "")
        case "denied":
            append(.denied, "blocked", obj["detail"] as? String ?? "")
        case "done":
            ok = obj["ok"] as? Bool ?? false
            if let sid = obj["sessionId"] as? String, !sid.isEmpty {
                lastSessionId = sid
                lastCwd = currentCwd
            }
        case "error":
            append(.error, "error", obj["message"] as? String ?? "unknown error")
            ok = false
        default:
            break
        }
    }

    private func append(_ kind: AgentEvent.Kind, _ title: String, _ body: String) {
        guard !(kind == .text && body.isEmpty) else { return }
        events.append(AgentEvent(kind: kind, title: title, body: body))
    }

    private func ended(status: Int32, err: String) {
        process = nil
        running = false
        finished = true
        // A clean exit with a done event already set `ok`. A crash with nothing parsed
        // still needs to say so rather than look like a silent success.
        if !ok, !events.contains(where: { $0.kind == .error }), status != 0 {
            let msg = err.split(separator: "\n").first.map(String.init) ?? "agent exited \(status)"
            append(.error, "error", msg)
        }
        title = ok ? "Done" : (events.contains { $0.kind == .error } ? "Failed" : "Stopped")
        Diag.log("agent: ended ok=\(ok) events=\(events.count)")
    }

    private func fail(_ message: String) {
        Diag.log("agent: failed — \(message)")
        append(.error, "error", message)
        running = false
        finished = true
        ok = false
        title = "Failed"
    }
}
