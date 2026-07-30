import AppKit
import Foundation
import Network

/// A loopback HTTP API that lets the agent drive other applications.
///
/// It lives inside this app rather than in a helper binary on purpose. Accessibility is
/// granted per code signature, so a second executable would need its own grant — and
/// ad-hoc signing changes the hash on every rebuild, which revokes it repeatedly (see
/// `FreeMode.checkTrust`). The app is already trusted, so the actuation stays here and only
/// the *decisions* arrive from outside.
///
/// The transport is HTTP because the agent's toolbox is Bash: `curl` needs no new plumbing on
/// the model side, and it means this API can be exercised from a terminal exactly as the agent
/// exercises it — which is the only way to test any of this without a controller.
///
/// Bound to 127.0.0.1 with a per-launch bearer token. This endpoint can click anything on the
/// screen, so it is deliberately not something left open to whatever else is on the machine.
@MainActor
final class UIControlServer {
    private let free: FreeMode
    private var listener: NWListener?
    private(set) var port: UInt16 = 0
    let token: String

    /// Set from the utterance when Noah asks to confirm before sending. While true the server
    /// refuses committing actions — see `isCommitting`.
    var holdCommits = false

    init(free: FreeMode) {
        self.free = free
        // Unguessable for the lifetime of one launch, which is all this needs to be.
        let alphabet = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
        self.token = String((0..<24).map { _ in alphabet.randomElement()! })
    }

    func start() {
        guard listener == nil else { return }
        do {
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
            let l = try NWListener(using: params)
            l.newConnectionHandler = { conn in
                conn.start(queue: .main)
                Task { @MainActor in self.receive(on: conn) }
            }
            l.stateUpdateHandler = { state in
                if case .ready = state {
                    Task { @MainActor in
                        self.port = l.port?.rawValue ?? 0
                        Diag.log("agent-ui: server on 127.0.0.1:\(self.port)")
                        // The token is deliberately NOT logged in normal use — the diag log is
                        // world-readable, and writing a credential into it would undo the
                        // point of having one. Env-gated so the API can be exercised by hand
                        // during development, which is the only way to test it without
                        // driving the whole voice path.
                        if ProcessInfo.processInfo.environment["MCW_UI_DEBUG"] != nil {
                            Diag.log("agent-ui: DEBUG token=\(self.token)")
                        }
                    }
                }
            }
            l.start(queue: .main)
            listener = l
        } catch {
            Diag.log("agent-ui: server failed to start — \(error.localizedDescription)")
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    // MARK: Request plumbing

    /// Reads one request, answers it, closes. No keep-alive: every call is a separate `curl`,
    /// so pipelining would be complexity for a case that never happens.
    private func receive(on conn: NWConnection, buffer: Data = Data()) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, done, _ in
            Task { @MainActor in
                var buf = buffer
                if let data { buf.append(data) }
                // Headers end at the blank line; a body may arrive on the same read.
                guard let headerEnd = buf.range(of: Data("\r\n\r\n".utf8)) else {
                    if done { conn.cancel() } else { self.receive(on: conn, buffer: buf) }
                    return
                }
                let head = String(decoding: buf[..<headerEnd.lowerBound], as: UTF8.self)
                let bodyStart = headerEnd.upperBound
                let declared = Self.contentLength(in: head)
                if buf.count - bodyStart < declared, !done {
                    self.receive(on: conn, buffer: buf)
                    return
                }
                let body = String(decoding: buf[bodyStart...], as: UTF8.self)
                let response = await self.route(head: head, body: body)
                conn.send(content: response, completion: .contentProcessed { _ in conn.cancel() })
            }
        }
    }

    private static func contentLength(in head: String) -> Int {
        for line in head.split(separator: "\r\n")
        where line.lowercased().hasPrefix("content-length:") {
            return Int(line.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) ?? 0
        }
        return 0
    }

    private func route(head: String, body: String) async -> Data {
        guard let request = head.split(separator: "\r\n").first else {
            return Self.reply(400, ["error": "bad request"])
        }
        let parts = request.split(separator: " ").map(String.init)
        guard parts.count >= 2 else { return Self.reply(400, ["error": "bad request"]) }
        let path = parts[1].split(separator: "?").first.map(String.init) ?? parts[1]

        // Auth on every route. A wrong token is indistinguishable from a missing one.
        guard head.contains("Authorization: Bearer \(token)") else {
            return Self.reply(401, ["error": "bad or missing token"])
        }

        let json = (try? JSONSerialization.jsonObject(with: Data(body.utf8)))
            as? [String: Any] ?? [:]

        do {
            // ?q= filters the target list. Measured on Slack: a full listing is 232 targets and
            // ~6,500 input tokens, and the agent fetches one per step — so most of a task's
            // latency was spent re-reading a list it mostly did not want. "?q=alex" is 14
            // targets and ~380 tokens, a 94% cut, with the full listing still one call away.
            let query = parts[1].split(separator: "?").dropFirst().first.map(String.init) ?? ""
            let filter = query.split(separator: "&")
                .first { $0.hasPrefix("q=") }
                .map { String($0.dropFirst(2)) }
                .flatMap { $0.replacingOccurrences(of: "+", with: " ").removingPercentEncoding }
            // ?expect=TextEdit — refuse rather than hand back the wrong app's tree.
            let expect = query.split(separator: "&")
                .first { $0.hasPrefix("expect=") }
                .map { String($0.dropFirst(7)) }
                .flatMap { $0.replacingOccurrences(of: "+", with: " ").removingPercentEncoding }

            switch path {
            case "/state":      return state()
            case "/targets":    return targets(matching: filter, expect: expect)
            case "/click":      return try click(json)
            case "/type":       return try type(json)
            case "/key":        return try key(json)
            case "/scroll":     return try scroll(json)
            case "/activate":   return await activate(json)
            case "/text":       return text()
            case "/screenshot": return screenshot()
            default:            return Self.reply(404, ["error": "no such route"])
            }
        } catch let e as FreeMode.ControlError {
            return Self.error(e)
        } catch {
            return Self.reply(500, ["error": error.localizedDescription])
        }
    }

    // MARK: Routes

    private func state() -> Data {
        let app = NSWorkspace.shared.frontmostApplication
        let isSelf = app?.bundleIdentifier == Bundle.main.bundleIdentifier
        return Self.reply(200, [
            "frontmost": app?.localizedName ?? "?",
            "bundleId": app?.bundleIdentifier ?? "",
            // Reported explicitly rather than as an empty target list: our own window being
            // in front is a real state, and "no targets" would read as a broken tree.
            "isModernCodeware": isSelf,
            "accessibilityTrusted": free.checkTrust(prompt: false),
            "generation": free.snapshotGeneration,
            "holdCommits": holdCommits,
        ])
    }

    private func targets(matching filter: String?, expect: String? = nil) -> Data {
        let app = NSWorkspace.shared.frontmostApplication
        // Asked for a specific app and got a different one: refuse. Returning the wrong tree is
        // worse than returning nothing, because it looks like a valid answer.
        if let want = expect?.lowercased(), !want.isEmpty {
            let have = (app?.localizedName ?? "").lowercased()
            if have.isEmpty || !(have.contains(want) || want.contains(have)) {
                return Self.reply(409, [
                    "error": "expected '\(expect!)' to be frontmost, but '\(app?.localizedName ?? "nothing")' is",
                    "hint": "POST /activate first and check its response",
                ])
            }
        }
        if app?.bundleIdentifier == Bundle.main.bundleIdentifier {
            return Self.reply(409, [
                "error": "Modern Codeware is frontmost — activate the app you want to drive first",
                "hint": "POST /activate {\"app\":\"Slack\"}",
            ])
        }
        // The snapshot is always the FULL tree — indices must stay stable and meaningful, so
        // filtering narrows what is reported, never what was captured. A filtered index still
        // addresses the same element.
        let (list, generation) = free.freezeSnapshot()
        var rows = list.enumerated().map { i, t in
            // No w/h: a click uses the centre, so size was pure payload. Role without the AX
            // prefix for the same reason.
            [
                "i": i,
                "role": t.role.hasPrefix("AX") ? String(t.role.dropFirst(2)) : t.role,
                "label": t.label,
                "x": Int(t.frame.midX), "y": Int(t.frame.midY),
                "keyboardFocus": t.isKeyboardFocus,
            ] as [String: Any]
        }
        if let needle = filter?.lowercased(), !needle.isEmpty {
            rows = rows.filter { (($0["label"] as? String) ?? "").lowercased().contains(needle) }
        }
        return Self.reply(200, [
            "app": free.appName,
            "generation": generation,
            "count": rows.count,
            "totalOnScreen": list.count,
            "targets": rows,
        ])
    }

    private func click(_ json: [String: Any]) throws -> Data {
        // A raw point is the escape hatch for anything AX cannot see.
        if let x = json["x"] as? Double, let y = json["y"] as? Double {
            try free.clickPoint(x: x, y: y)
            return Self.reply(200, ["clicked": "point", "generation": free.snapshotGeneration])
        }
        let index: Int
        if let label = json["label"] as? String {
            index = try free.resolve(label: label)
        } else if let i = json["i"] as? Int {
            index = i
        } else {
            return Self.reply(400, ["error": "need i, label, or x+y"])
        }
        guard let generation = (json["generation"] as? Int) ?? (json["gen"] as? Int) else {
            return Self.reply(400, ["error": "need the generation from GET /targets"])
        }
        // The commit gate: refuse the irreversible thing rather than trusting the caller to
        // have decided it was safe.
        if holdCommits, free.snapshot.indices.contains(index),
           Self.isCommitting(label: free.snapshot[index].label) {
            throw FreeMode.ControlError.blockedPendingConfirmation(free.snapshot[index].label)
        }
        try free.clickSnapshot(index: index, generation: generation)
        return Self.reply(200, ["clicked": index, "generation": free.snapshotGeneration])
    }

    private func type(_ json: [String: Any]) throws -> Data {
        guard let text = json["text"] as? String, !text.isEmpty else {
            return Self.reply(400, ["error": "need text"])
        }
        if let wrong = wrongApp(json) { return wrong }
        free.insert(text)
        return Self.reply(200, ["typed": text.count, "generation": free.snapshotGeneration])
    }

    /// Refuse when the frontmost app is not the one the caller believes it is acting on.
    ///
    /// Found by testing: typing goes to whatever holds keyboard focus, and the snapshot
    /// generation only guards *clicks*. On a live desktop the frontmost app can change
    /// between looking and typing — a human clicks something, an app raises itself — and the
    /// consequence is a sentence landing in a stranger's window. So the caller states which
    /// app it means and this checks, rather than trusting that nothing moved.
    private func wrongApp(_ json: [String: Any]) -> Data? {
        guard let expected = json["expectApp"] as? String else { return nil }
        let actual = NSWorkspace.shared.frontmostApplication?.localizedName ?? ""
        guard actual.lowercased() != expected.lowercased() else { return nil }
        return Self.reply(409, [
            "error": "expected \(expected) to be frontmost, but it is \(actual)",
            "frontmost": actual,
            "hint": "POST /activate then GET /targets before acting again",
        ])
    }

    private func key(_ json: [String: Any]) throws -> Data {
        guard let name = json["name"] as? String else {
            return Self.reply(400, ["error": "need name"])
        }
        let mods = json["mods"] as? [String] ?? []
        if let wrong = wrongApp(json) { return wrong }
        // Return in a composer is Send in most chat apps, so it counts as a commit.
        if holdCommits, ["enter", "return"].contains(name.lowercased()), mods.isEmpty {
            throw FreeMode.ControlError.blockedPendingConfirmation("press \(name)")
        }
        try free.sendKey(name, mods: mods)
        return Self.reply(200, ["pressed": name, "generation": free.snapshotGeneration])
    }

    private func scroll(_ json: [String: Any]) throws -> Data {
        let dy = json["dy"] as? Int ?? -120
        try free.scrollAt(index: json["i"] as? Int, by: dy)
        return Self.reply(200, ["scrolled": dy, "generation": free.snapshotGeneration])
    }

    /// Bring an app forward and DO NOT RETURN until it is actually frontmost.
    ///
    /// Measured: returning immediately cost two whole turns on every app switch — the agent
    /// looked, saw the previous app still in front, and had to activate again. At six seconds
    /// of model time per turn that was twelve seconds of pure waste, which is worse than
    /// holding this connection open for a few hundred milliseconds. Waiting here also means the
    /// reply can state what is frontmost as a fact rather than a hope.
    private func activate(_ json: [String: Any]) async -> Data {
        guard let app = json["app"] as? String else {
            return Self.reply(400, ["error": "need app"])
        }
        guard free.activate(appNamed: app) else {
            return Self.reply(404, ["error": "no app named '\(app)'"])
        }
        // Poll rather than trust a notification: a cold launch can take a second, and the
        // workspace notification was measured not to fire reliably for every transition.
        let deadline = Date().addingTimeInterval(4)
        var frontmost = ""
        while Date() < deadline {
            frontmost = NSWorkspace.shared.frontmostApplication?.localizedName ?? ""
            if frontmost.lowercased().contains(app.lowercased())
                || app.lowercased().contains(frontmost.lowercased()), !frontmost.isEmpty {
                // Give the window a beat to draw before anyone walks its tree, or the first
                // snapshot catches a half-built UI.
                try? await Task.sleep(for: .milliseconds(350))
                free.refresh()
                return Self.reply(200, ["activated": app, "frontmost": frontmost,
                                        "ready": true])
            }
            try? await Task.sleep(for: .milliseconds(120))
        }
        // A hard error, not 200-with-a-flag. The bug this whole path exists to fix was a
        // success report that the caller skimmed past: it activated TextEdit, snapshotted
        // Messages, found no text field and declared the job done. A status the caller cannot
        // mistake for "fine" is the only reliable way to stop that.
        return Self.reply(409, [
            "error": "asked for '\(app)' but '\(frontmost)' is frontmost after 4s",
            "hint": "it may not have launched — GET /state before acting",
        ])
    }

    /// What the screen SAYS, as opposed to what can be clicked on it. /targets cannot answer
    /// this — it only carries interactive elements — which is why reading a DM thread came back
    /// empty while the conversation was plainly open.
    private func text() -> Data {
        let app = NSWorkspace.shared.frontmostApplication
        if app?.bundleIdentifier == Bundle.main.bundleIdentifier {
            return Self.reply(409, [
                "error": "Modern Codeware is frontmost — activate the app you want to read",
                "hint": "POST /activate {\"app\":\"Slack\"}",
            ])
        }
        let lines = free.readableText()
        return Self.reply(200, [
            "app": free.appName,
            "count": lines.count,
            // Flat strings in reading order: the agent wants to read a conversation, and a
            // structure with a role per line is noise for that.
            "lines": lines.map { $0.text },
        ])
    }

    private func screenshot() -> Data {
        guard let url = free.captureScreen() else {
            return Self.reply(503, [
                "error": "Screen Recording permission not granted to Modern Codeware",
                "hint": "System Settings › Privacy & Security › Screen Recording",
            ])
        }
        return Self.reply(200, ["path": url.path,
                                "note": "use the Read tool on this path to see it"])
    }

    // MARK: Commit detection

    /// Labels that commit something outward. Taken from the verb list the deleted plan
    /// executor used, for the same reason it had one: the cost of being wrong is a
    /// half-heard sentence arriving on someone else's screen.
    private static let committingVerbs = [
        "send", "submit", "post", "publish", "reply", "delete", "remove",
        "merge", "approve", "confirm", "archive", "leave", "unsend", "discard",
    ]

    private static func isCommitting(label: String) -> Bool {
        let l = label.lowercased()
        return committingVerbs.contains {
            l == $0 || l.hasPrefix($0 + " ") || l.hasSuffix(" " + $0)
        }
    }

    // MARK: Replies

    private static func error(_ e: FreeMode.ControlError) -> Data {
        switch e {
        case .notTrusted:
            return reply(503, ["error": "Accessibility not granted to Modern Codeware",
                               "hint": "System Settings › Privacy & Security › Accessibility"])
        case .staleSnapshot(let current):
            return reply(409, [
                "error": "stale snapshot — the screen changed since you looked",
                "currentGeneration": current,
                "hint": "GET /targets again and use the new generation",
            ])
        case .noSuchTarget(let count):
            return reply(404, ["error": "no such target", "snapshotCount": count])
        case .ambiguous(let hits):
            // The whole point of this response: more than one match is not resolved by
            // guessing. The caller has to come back to Noah with the candidates.
            return reply(409, [
                "error": "ambiguous — more than one target matches",
                "candidates": hits.map { ["i": $0.index, "label": $0.label, "role": $0.role] },
                "hint": "ask which one, then click by i",
            ])
        case .blockedPendingConfirmation(let what):
            return reply(423, [
                "error": "held for confirmation: \(what)",
                "hint": "you were asked to confirm before sending — stop and say what is staged",
            ])
        }
    }

    private static func reply(_ status: Int, _ payload: [String: Any]) -> Data {
        let body = (try? JSONSerialization.data(withJSONObject: payload,
                                               options: [.sortedKeys])) ?? Data("{}".utf8)
        var head = "HTTP/1.1 \(status) \(status == 200 ? "OK" : "Error")\r\n"
        head += "Content-Type: application/json\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Connection: close\r\n\r\n"
        return Data(head.utf8) + body
    }
}
