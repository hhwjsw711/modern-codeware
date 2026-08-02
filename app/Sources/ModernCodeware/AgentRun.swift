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

/// What a finished run wants from you, so the notifier can pick a feel.
///
/// The distinction is the whole point: an acknowledged instruction that cleared itself is a
/// quiet "done", but an answer waiting to be read or a failure that must not be missed is a
/// "come back". Same as the screen already treats them — one auto-dismisses, the other waits.
enum AgentNotice { case done, attention }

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

    /// Fired once when a run ends, so something off-screen — a controller rumble — can tell you
    /// without you watching. Set by the app, which owns the controller; AgentRun stays ignorant of
    /// how the notice is delivered.
    var onNotify: ((AgentNotice) -> Void)?
    /// Streamed PROSE only — tool lines and errors are not routed here. Speech reads what a person
    /// would say; "running Bash" forty times is not that.
    var onProse: ((String) -> Void)?
    /// Fired when a run stops, whatever the outcome — done, failed, or cancelled. `cancelled` is
    /// passed because a queued follow-up should go with the run it was queued behind: killing the
    /// work means abandoning the whole line of it, not lining up the next instruction for a thread
    /// you just gave up on.
    var onEnded: ((_ cancelled: Bool) -> Void)?
    /// Guards against a double-fire: only one of fail()/ended() runs per start, but a flag makes
    /// that a guarantee rather than a thing to re-verify every time the flow changes.
    private var notified = false

    /// The session the CLI reported for the last run, and the directory it ran in. Threaded
    /// into the next command so LT is one continuous conversation, not a fresh session each
    /// time — deliberately NOT cleared between runs, only when a new chat is started.
    /// Persisted, not just held in memory.
    ///
    /// "One session we always append to" cannot survive a relaunch otherwise — and the app is
    /// relaunched constantly during development. Without this, quitting silently started a fresh
    /// thread while the Chat section showed nothing, even though the conversation was sitting in
    /// Claude Code's store the whole time.
    private(set) var lastSessionId: String? {
        didSet { UserDefaults.standard.set(lastSessionId, forKey: "agent.lastSessionId") }
    }
    private(set) var lastCwd: String? {
        didSet { UserDefaults.standard.set(lastCwd, forKey: "agent.lastCwd") }
    }

    init() {
        lastSessionId = UserDefaults.standard.string(forKey: "agent.lastSessionId")
        lastCwd = UserDefaults.standard.string(forKey: "agent.lastCwd")
        if let id = lastSessionId {
            Diag.log("agent: resuming thread \(id.prefix(8)) from a previous launch")
        }
    }

    /// Whether this run's reply is worth reading, or just worth acknowledging.
    ///
    /// An instruction ("open Slack and tell Alex hi") has no answer — you watched it happen,
    /// and a card restating it is one more thing to dismiss. A question ("what is failing on
    /// that PR") is the opposite: the reply IS the point. So a question shows the card and an
    /// instruction shows a brief Done that leaves on its own.
    ///
    /// Decided from the utterance rather than from the reply, because the reply always looks
    /// like prose whatever was asked — and decided in code, not by the model, for the same
    /// reason as every other gate here.
    private(set) var wantsAnswer = false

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

    /// Does this utterance ask for information back?
    ///
    /// Leading interrogative, or an explicit request to be told something. Deliberately narrow:
    /// a false negative costs one glance at a Done chip, while a false positive puts a card in
    /// front of you that has to be dismissed — so the bias is toward staying quiet.
    static func isQuestion(_ text: String) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasSuffix("?") { return true }
        let openers = ["what", "why", "how", "when", "who", "where", "which", "whose",
                       "is ", "are ", "was ", "were ", "does ", "do ", "did ", "can ",
                       "could ", "should ", "will ", "any ", "am i", "have i", "has "]
        if openers.contains(where: { t.hasPrefix($0) }) { return true }
        // "tell me…", "summarise…", "show me…" are questions wearing an imperative.
        let asks = ["tell me", "show me", "summarise", "summarize", "explain",
                    "describe", "list ", "check whether", "check if", "find out",
                    "look up", "read me", "what's", "whats"]
        return asks.contains { t.contains($0) }
    }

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
               uiPort: UInt16 = 0, uiToken: String = "", holdCommits: Bool = false,
               model: String? = nil, effort: String? = nil, swear: Bool = false) {
        // Refusing a second concurrent run is right; refusing it SILENTLY is not. Replaying a row
        // from the history while something was still going looked exactly like a dead button, and
        // took a log-dig to tell apart from broken routing.
        guard !running else {
            Diag.log("agent: refused, a run is already going — \"\(prompt.prefix(60))\"")
            return
        }
        notified = false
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
        wantsAnswer = Self.isQuestion(prompt)
        runID += 1
        // The prompt and the port both get logged, because "it said done and did nothing" cannot
        // be diagnosed without them: a zero port means the sidecar omitted the whole screen-control
        // section, so the agent had no hands and answered instead of acting — and that looks
        // identical from the outside to a model that simply chose not to act.
        Diag.log("agent: start in \(cwd)\(sessionId.map { " resume \($0)" } ?? "") "
                 + "uiPort=\(uiPort) hold=\(holdCommits) prompt=\"\(prompt.prefix(80))\"")

        // uiPort/uiToken are the agent's hands on other apps. A zero port means the control
        // server never came up, and the sidecar then omits the UI section from its prompt
        // rather than advertising a tool that cannot be called — describing capabilities that
        // do not exist is how a model ends up reporting work it never did.
        // model/effort/swear come from the radial. model and effort were accepted as parameters and
        // then left OUT of this dictionary, so every run silently used the sidecar's default tier
        // no matter what the dial said — the setting persisted, logged, displayed, and changed
        // nothing. Half-connected plumbing is worse than none, because it reports success.
        let payload: [String: Any] = [
            "prompt": prompt, "cwd": cwd, "claudePath": claude,
            "sessionId": sessionId as Any,
            "uiPort": Int(uiPort), "uiToken": uiToken, "holdCommits": holdCommits,
            "model": model as Any, "effort": effort as Any, "swear": swear,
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
    /// Ⓑ while a run is live. Terminating is asynchronous, so `ended` fires a moment later —
    /// and it used to set `finished = true`, which brought the card straight back and made the
    /// press look like it had done nothing. The flag tells `ended` this run was dismissed on
    /// purpose and has nothing left to show.
    private var dismissedByUser = false

    /// Bumped every run. The auto-dismiss timer carries the value it was scheduled under, so a
    /// new run started inside the delay window cannot have its card cleared by the old timer.
    private var runID = 0

    func cancel() {
        guard running else { return }
        Diag.log("agent: cancelled")
        dismissedByUser = true
        process?.terminate()
    }

    /// Clear a finished run off the screen. Only when nothing is in flight.
    /// Forget the thread, so the next command opens a fresh conversation.
    ///
    /// Only the pointers are dropped — the old transcript stays in Claude Code's store and stays
    /// readable, which is the point of the Chat section. `lastSessionId` had no reset path at all
    /// before this, despite a comment claiming it was cleared "when a new chat is started"; there
    /// was no such path to clear it.
    func startNewSession() {
        Diag.log("agent: new session (was \(lastSessionId?.prefix(8) ?? "none"))")
        lastSessionId = nil
        lastCwd = nil
        events = []
        finished = false
        title = ""
    }

    /// Clear the card. Deliberately does NOT require the run to be stopped: Ⓑ cancels first,
    /// and terminate is asynchronous, so requiring `!running` meant the very press that killed
    /// a run could not also clear its card.
    func dismiss() {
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
            let text = (obj["text"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            append(.text, "", text)
            if !text.isEmpty { onProse?(text) }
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
        // Dismissed on purpose: stay cleared instead of resurrecting the card to report a
        // "Stopped" outcome nobody asked to see.
        if dismissedByUser {
            dismissedByUser = false
            events = []
            finished = false
            title = ""
            Diag.log("agent: ended (dismissed)")
            onEnded?(true)
            return
        }
        finished = true
        // A clean exit with a done event already set `ok`. A crash with nothing parsed
        // still needs to say so rather than look like a silent success.
        if !ok, !events.contains(where: { $0.kind == .error }), status != 0 {
            let msg = err.split(separator: "\n").first.map(String.init) ?? "agent exited \(status)"
            append(.error, "error", msg)
        }
        title = ok ? "Done" : (events.contains { $0.kind == .error } ? "Failed" : "Stopped")
        Diag.log("agent: ended ok=\(ok) events=\(events.count)")
        onEnded?(false)
        // A clean, self-clearing acknowledgement is a quiet "done"; anything that will sit on
        // screen waiting for you — an answer to read, or a failure — is a "come back". Same split
        // the auto-dismiss below makes.
        signalOutcome(ok && !wantsAnswer ? .done : .attention)

        // An acknowledged instruction clears itself. Only this case: a question's answer waits
        // for Ⓑ because you are reading it, and a failure waits because it is the one outcome
        // you must not miss. 1.6s is long enough to register and short enough not to nag.
        if ok, !wantsAnswer {
            let generation = runID
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
                guard let self, self.runID == generation, !self.running else { return }
                Diag.log("agent: acknowledgement cleared itself")
                self.dismiss()
            }
        }
    }

    private func fail(_ message: String) {
        Diag.log("agent: failed — \(message)")
        append(.error, "error", message)
        running = false
        finished = true
        ok = false
        title = "Failed"
        signalOutcome(.attention)
    }

    /// Fire the end-of-run notice exactly once. Both fail() and ended() route through here; only
    /// one runs per start, and the flag makes "once" a guarantee rather than an assumption.
    private func signalOutcome(_ notice: AgentNotice) {
        guard !notified else { return }
        notified = true
        onNotify?(notice)
    }
}
