import Foundation
import Observation

/// One direct-message conversation.
struct DM: Identifiable, Hashable {
    let id: String            // channel id, always `D…` for a 1:1
    let userID: String
    var name: String
    var lastText: String
    var lastTS: Double
    var unread: Bool
    var avatar: URL?
    /// Distinguishes "we asked and there is nothing" from "we have not asked yet". Without
    /// it, unfetched rows rendered as "No messages", which is a claim about Slack's data
    /// made from our own laziness.
    var previewLoaded = false

    var relative: String {
        guard lastTS > 0 else { return "" }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f.localizedString(for: Date(timeIntervalSince1970: lastTS), relativeTo: Date())
    }
}

/// One thread you'd be notified about — the achievable reconstruction of Slack's Activity
/// feed, which has no public API (verified: activity.list is unknown_method, thread
/// subscriptions are not_allowed_token_type for a user token). Slack auto-subscribes you to
/// any thread you posted in or were @'d in, so the feed is: those threads, whichever have a
/// reply from someone else that is newer than your last message in them. `@channel`/`@here`
/// are deliberately excluded — 689 and 15,970 hits respectively, every announcement in every
/// channel, which is noise not notification.
struct Activity: Identifiable, Hashable {
    let id: String            // channelID/rootTs — one entry per thread
    let channelID: String
    let channelName: String
    let userID: String        // author of the latest reply that isn't yours
    let userName: String
    let text: String          // that reply's text
    let ts: Double            // its timestamp — what the feed sorts and dates by
    /// The thread ROOT ts, verbatim, for the deep link — opening jumps to the thread, and
    /// a reformatted Double loses the microseconds Slack matches on.
    let rootTsRaw: String
    let unread: Bool          // the latest reply is newer than your last message
    let mentioned: Bool       // you were @-tagged somewhere in the thread
    let replyCount: Int

    var relative: String {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f.localizedString(for: Date(timeIntervalSince1970: ts), relativeTo: Date())
    }
}

struct SlackMessage: Identifiable, Hashable {
    let id: String            // the `ts`, which Slack guarantees unique per channel
    let userID: String
    let text: String
    let ts: Double
    let mine: Bool
}

/// Slack over a user token plus Socket Mode.
///
/// Both halves are measured (see FINDINGS): the user token reads DM list, history and
/// names; `message.im` subscribed as a *user* event delivers Noah's own conversations
/// over the socket, which is the claim no Slack doc actually makes.
///
/// Deliberately not the agent path. Claude's Slack connector is a claude.ai connector and
/// is invisible to a headless spawn, and even if it were not, D5's point stands: an agent
/// turn is something you initiate, and a notification is something that arrives.
/// Request/response cannot produce push.
@Observable
@MainActor
final class SlackClient {
    enum State: Equatable {
        case idle
        case noCredentials(String)
        case connecting
        case live
        case failed(String)
    }

    private(set) var state: State = .idle
    private(set) var dms: [DM] = []
    private(set) var activity: [Activity] = []
    /// Messages for the open thread, oldest first.
    private(set) var thread: [SlackMessage] = []
    private(set) var threadChannel: String?

    private var userToken = ""
    private var appToken = ""
    private var me = ""
    private var handle = ""   // for `from:@handle` search — auth.test's `user`
    private(set) var teamID = ""
    private var names: [String: String] = [:]
    private var avatars: [String: URL] = [:]
    private var socket: URLSessionWebSocketTask?
    private var reconnectAttempt = 0
    /// Guards against overlapping reconnect chains: both the receive failure path and a
    /// `disconnect` frame can fire for one dead socket, and each used to start its own
    /// backoff, so the delays interleaved and the attempt counter looked like it reset.
    private var reconnecting = false

    /// How many DMs get a name and avatar before previews start. Only about this many fit
    /// on screen, so the rest can resolve while you are already reading.
    private static let firstScreen = 12

    private static func credential(_ name: String) -> String? {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".config/modern-codeware/\(name)")
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: Lifecycle

    func start() async {
        guard case .idle = state else { return }
        guard let user = Self.credential("slack-user-token") else {
            state = .noCredentials("slack-user-token missing — see README")
            return
        }
        guard let app = Self.credential("slack-app-token") else {
            state = .noCredentials("slack-app-token missing — see README")
            return
        }
        userToken = user
        appToken = app
        state = .connecting

        switch await call("auth.test", token: userToken) {
        case .success(let json):
            me = json["user_id"] as? String ?? ""
            handle = json["user"] as? String ?? ""
            teamID = json["team_id"] as? String ?? ""
        case .failure(let why):
            state = .failed(why)
            return
        }
        // Socket first, backfill second. The reverse order meant the whole DM load —
        // one users.info per person plus a history call each, all sequential — had to
        // finish before a single live message could arrive, so push was dead for the
        // first minute after launch. Backfill is what can wait; the socket is not.
        await resolveNames(for: [me])
        connect()
        // Activity first: it is the couch's "does anything want me" glance, so it should
        // populate before the DM list, which needs a call per conversation.
        await loadActivity()
        await loadDMs()
    }

    /// One thread you're subscribed to, before its tail is fetched.
    private struct Candidate {
        let channelID: String
        let channelName: String
        let rootTs: String     // thread root, parsed from the permalink
        var mentioned: Bool
        var seenTs: Double     // newest search hit for this thread, for the cap
    }

    /// Rebuilds the Activity feed: threads you posted in or were @'d in, whichever have a
    /// newer reply from someone else. See the `Activity` doc for why this is the feed rather
    /// than a notifications endpoint (there isn't one) or `@channel` (noise).
    func loadActivity() async {
        guard !me.isEmpty else { return }

        // Two searches define the subscription set: mentions of you, and threads you spoke
        // in. `from:` needs the handle; without it, mentions alone still work.
        var queries = ["<@\(me)>"]
        if !handle.isEmpty { queries.append("from:@\(handle)") }
        var candidates: [String: Candidate] = [:]   // keyed channelID/rootTs
        for (qi, q) in queries.enumerated() {
            guard case .success(let json) = await call(
                "search.messages", token: userToken,
                query: ["query": q, "count": "40", "sort": "timestamp"]) else { continue }
            let matches = ((json["messages"] as? [String: Any])?["matches"] as? [[String: Any]]) ?? []
            let isMentionQuery = qi == 0
            for m in matches {
                guard let ts = m["ts"] as? String,
                      let permalink = m["permalink"] as? String else { continue }
                let channel = m["channel"] as? [String: Any] ?? [:]
                let channelID = channel["id"] as? String ?? ""
                guard !channelID.isEmpty else { continue }
                // The root is the permalink's `thread_ts` when this hit is a reply; a hit
                // with none is itself a root (or a standalone message).
                let root = Self.threadRoot(permalink: permalink) ?? ts
                let key = "\(channelID)/\(root)"
                let hitTs = Double(ts) ?? 0
                if var c = candidates[key] {
                    c.mentioned = c.mentioned || isMentionQuery
                    c.seenTs = max(c.seenTs, hitTs)
                    candidates[key] = c
                } else {
                    candidates[key] = Candidate(
                        channelID: channelID,
                        channelName: channel["name"] as? String ?? "?",
                        rootTs: root, mentioned: isMentionQuery, seenTs: hitTs)
                }
            }
        }

        // Cap before the fan-out: each survivor is one conversations.replies call, and this
        // is a triage glance, not an archive. Mentions sort first so your own recent posts —
        // which are the newest hits and mostly resolve to self-only threads that get dropped
        // — can never crowd a real @-mention out of the window.
        let top = candidates.values
            .sorted { a, b in
                if a.mentioned != b.mentioned { return a.mentioned }
                return a.seenTs > b.seenTs
            }
            .prefix(24)

        // `last_read` per channel is what makes "unread" mean *unseen* rather than
        // *unreplied* — measured, that is 3 threads waiting on you versus 20. One
        // conversations.info per unique channel, fetched before the tails so the fan-out
        // can decide unread. Channels dedupe, so this is ~12 calls, not 24.
        var lastRead: [String: Double] = [:]
        await withTaskGroup(of: (String, Double)?.self) { group in
            for ch in Set(top.map(\.channelID)) {
                group.addTask { await self.lastRead(for: ch) }
            }
            for await pair in group { if let pair { lastRead[pair.0] = pair.1 } }
        }

        // Fetch tails concurrently. On a @MainActor class the awaits still overlap at the
        // network, so the threads resolve in about the time of the slowest, not their sum.
        var built: [Activity] = []
        var authors = Set<String>()
        await withTaskGroup(of: Activity?.self) { group in
            for c in top {
                let lr = lastRead[c.channelID] ?? 0
                group.addTask { await self.activityFor(c, lastRead: lr) }
            }
            for await item in group {
                if let item { built.append(item); authors.insert(item.userID) }
            }
        }
        await resolveNames(for: Array(authors))
        activity = built
            .map { a in Activity(id: a.id, channelID: a.channelID, channelName: a.channelName,
                                 userID: a.userID, userName: names[a.userID] ?? a.userName,
                                 text: a.text, ts: a.ts, rootTsRaw: a.rootTsRaw,
                                 unread: a.unread, mentioned: a.mentioned, replyCount: a.replyCount) }
            .sorted {
                // Unread first, then by recency — the couch reads top-down and wants the
                // things actually waiting on it before the ones it has already seen.
                if $0.unread != $1.unread { return $0.unread }
                return $0.ts > $1.ts
            }
        Diag.log("slack: activity \(activity.count) threads, \(activity.filter(\.unread).count) unread")
    }

    /// A channel's `last_read` timestamp. Its own MainActor method rather than an inline
    /// `call` in the task closure — the CallResult is not Sendable, so it must be consumed
    /// on the actor and only the Sendable tuple crosses the task boundary.
    private func lastRead(for channelID: String) async -> (String, Double)? {
        guard case .success(let json) = await call(
            "conversations.info", token: userToken, query: ["channel": channelID]) else { return nil }
        let lr = (json["channel"] as? [String: Any])?["last_read"] as? String
        return (channelID, Double(lr ?? "") ?? 0)
    }

    /// Pulls one thread's tail and decides whether it's a live notification.
    private func activityFor(_ c: Candidate, lastRead: Double) async -> Activity? {
        guard case .success(let json) = await call(
            "conversations.replies", token: userToken,
            query: ["channel": c.channelID, "ts": c.rootTs, "limit": "200"]) else { return nil }
        let msgs = (json["messages"] as? [[String: Any]] ?? [])
            .compactMap { m -> (user: String, text: String, ts: Double)? in
                guard let ts = m["ts"] as? String else { return nil }
                return (m["user"] as? String ?? "",
                        (m["text"] as? String ?? "").replacingOccurrences(of: "\n", with: " "),
                        Double(ts) ?? 0)
            }
            .sorted { $0.ts < $1.ts }
        guard !msgs.isEmpty else { return nil }
        // The latest message that isn't yours is the thing that would have notified you. A
        // thread only you have spoken in is not a notification.
        guard let latest = msgs.last(where: { $0.user != me }) else { return nil }
        // Unread means *unseen*: its latest foreign reply is newer than the channel's
        // last_read. Only claimed when last_read is known — a channel whose read state we
        // could not fetch is left un-pipped rather than falsely flagged.
        let unread = lastRead > 0 && latest.ts > lastRead
        return Activity(
            id: "\(c.channelID)/\(c.rootTs)",
            channelID: c.channelID, channelName: c.channelName,
            userID: latest.user, userName: latest.user,
            text: latest.text, ts: latest.ts, rootTsRaw: c.rootTs,
            unread: unread, mentioned: c.mentioned,
            replyCount: max(msgs.count - 1, 0))
    }

    /// `thread_ts` from a message permalink's query, if it is a threaded reply.
    private static func threadRoot(permalink: String) -> String? {
        URLComponents(string: permalink)?.queryItems?
            .first { $0.name == "thread_ts" }?.value
    }

    // MARK: Web API

    private enum CallResult {
        case success([String: Any])
        case failure(String)
    }

    /// Slack accepts GET with query params for reads. Errors arrive as `ok: false` with
    /// HTTP 200, so the status code says nothing — the body is the only signal.
    private func call(_ method: String, token: String,
                      query: [String: String] = [:], post: Bool = false) async -> CallResult {
        var comps = URLComponents(string: "https://slack.com/api/\(method)")!
        if !query.isEmpty {
            comps.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = comps.url else { return .failure("bad url for \(method)") }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        // Reads take GET; `apps.connections.open` is write-shaped and rejects GET. This
        // failed silently as a plain call failure, which surfaced as an endless reconnect
        // loop with no error on screen — the socket never reached `hello`.
        if post { request.httpMethod = "POST" }
        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { return .failure("\(method): unreadable response") }
            guard json["ok"] as? Bool == true else {
                return .failure("\(method): \(json["error"] as? String ?? "failed")")
            }
            return .success(json)
        } catch {
            return .failure("\(method): \(error.localizedDescription)")
        }
    }

    /// One type per call. Measured: `types=im,mpim` returns *channel* ids rather than the
    /// union, encoded or not, and still answers `ok: true` — so a combined query fails
    /// silently and hands back the wrong kind of object.
    func loadDMs() async {
        switch await call("users.conversations", token: userToken,
                          query: ["types": "im", "limit": "60", "exclude_archived": "true"]) {
        case .failure(let why):
            state = .failed(why)
        case .success(let json):
            let channels = json["channels"] as? [[String: Any]] ?? []
            var loaded: [DM] = []
            for channel in channels {
                guard let id = channel["id"] as? String,
                      let userID = channel["user"] as? String else { continue }
                loaded.append(DM(id: id, userID: userID, name: userID,
                                 lastText: "", lastTS: 0, unread: false,
                                 avatar: avatars[userID]))
            }
            dms = loaded
            // Enough for the first screen, then everything. Each stage publishes as it
            // lands, so the list fills in rather than waiting on the slowest lookup.
            await resolveNames(for: loaded.prefix(Self.firstScreen).map(\.userID))
            await resolveNames(for: loaded.map(\.userID))
            await loadPreviews()
        }
    }

    /// `users.info` per person, cached. There is a bulk `users.list`, but on a large
    /// workspace it pages through thousands of members to find the handful in a DM list.
    private func resolveNames(for ids: [String]) async {
        for id in Set(ids) where names[id] == nil {
            if case .success(let json) = await call("users.info", token: userToken,
                                                    query: ["user": id]),
               let user = json["user"] as? [String: Any] {
                names[id] = (user["real_name"] as? String)
                    ?? (user["name"] as? String) ?? id
                // 72px: the row draws at 44pt, so 72 covers 2x without pulling 512px
                // images for a list of forty people.
                if let profile = user["profile"] as? [String: Any],
                   let image = (profile["image_72"] as? String)
                            ?? (profile["image_48"] as? String),
                   let url = URL(string: image) {
                    avatars[id] = url
                }
            }
        }
        for i in dms.indices {
            dms[i].name = names[dms[i].userID] ?? dms[i].userID
            dms[i].avatar = avatars[dms[i].userID]
        }
    }

    /// Every DM, not a prefix. One history call each is ~40 calls, which Tier 3 absorbs
    /// comfortably, and the alternative was rows claiming to be empty because they were
    /// never asked. Marked loaded either way so a genuinely empty DM reads as empty.
    private func loadPreviews() async {
        for i in dms.indices {
            let channel = dms[i].id
            let result = await call("conversations.history", token: userToken,
                                    query: ["channel": channel, "limit": "1"])
            // The list may have reordered while this was in flight, so find the row again
            // by id rather than trusting the index we started with.
            guard let row = dms.firstIndex(where: { $0.id == channel }) else { continue }
            dms[row].previewLoaded = true
            if case .success(let json) = result,
               let latest = (json["messages"] as? [[String: Any]])?.first {
                dms[row].lastText = (latest["text"] as? String ?? "")
                    .replacingOccurrences(of: "\n", with: " ")
                dms[row].lastTS = Double(latest["ts"] as? String ?? "") ?? 0
            }
            // Sorted as they arrive, so the newest conversations rise while it loads
            // rather than the order snapping once at the end.
            sortDMs()
        }
    }

    private func sortDMs() {
        dms.sort { $0.lastTS > $1.lastTS }
    }

    /// Ⓐ on a DM card.
    func openThread(_ channel: String) async {
        threadChannel = channel
        thread = []
        guard case .success(let json) = await call(
            "conversations.history", token: userToken,
            query: ["channel": channel, "limit": "200"]) else { return }
        let raw = json["messages"] as? [[String: Any]] ?? []
        var out: [SlackMessage] = []
        for m in raw {
            guard let ts = m["ts"] as? String else { continue }
            let userID = m["user"] as? String ?? ""
            out.append(SlackMessage(id: ts, userID: userID,
                                    text: m["text"] as? String ?? "",
                                    ts: Double(ts) ?? 0, mine: userID == me))
        }
        await resolveNames(for: out.map(\.userID))
        // Slack returns newest first; reading order is the other way round.
        thread = out.reversed()
        if let i = dms.firstIndex(where: { $0.id == channel }) { dms[i].unread = false }
    }

    func closeThread() {
        threadChannel = nil
        thread = []
    }

    func name(for userID: String) -> String { names[userID] ?? userID }
    func avatar(for userID: String) -> URL? { avatars[userID] }

    /// Sending. Requires the `chat:write` user scope, added after the fact — the first
    /// install deliberately had no write access at all, on the principle that a
    /// voice-driven surface should not be able to post until asked for.
    ///
    /// Returns success rather than throwing: the caller is a button press, and what it
    /// needs to know is whether to clear the draft.
    func send(_ text: String, to channel: String) async -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        switch await call("chat.postMessage", token: userToken,
                          query: ["channel": channel, "text": trimmed], post: true) {
        case .success:
            Diag.log("slack: sent \(trimmed.count) chars to \(channel)")
            // The socket echoes our own message back, which is what appends it to the
            // thread — so nothing is inserted locally and there is no risk of a double.
            return true
        case .failure(let why):
            Diag.log("slack: send failed — \(why)")
            state = .failed(why)
            return false
        }
    }

    // MARK: Socket Mode

    private func connect() {
        Task { await openSocket() }
    }

    private func openSocket() async {
        guard case .success(let json) = await call("apps.connections.open",
                                                  token: appToken, post: true) else {
            state = .failed("apps.connections.open failed")
            scheduleReconnect()
            return
        }
        guard let urlString = json["url"] as? String, let url = URL(string: urlString) else {
            state = .failed("no socket url")
            scheduleReconnect()
            return
        }
        let task = URLSession.shared.webSocketTask(with: url)
        socket = task
        task.resume()
        receive(on: task)
    }

    /// One `receive` at a time, re-armed after each frame. URLSessionWebSocketTask
    /// delivers exactly one message per call, so the loop *is* the subscription.
    private func receive(on task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            Task { @MainActor in
                guard let self, self.socket === task else { return }
                switch result {
                case .failure(let error):
                    self.state = .failed(error.localizedDescription)
                    self.scheduleReconnect()
                case .success(let message):
                    if case .string(let text) = message { self.handle(text, on: task) }
                    self.receive(on: task)
                }
            }
        }
    }

    private func handle(_ text: String, on task: URLSessionWebSocketTask) {
        guard let data = text.data(using: .utf8),
              let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return }

        // Ack first, always. Slack redelivers any unacknowledged envelope, so a client
        // that skips this looks correct and then duplicates every message.
        if let envelope = frame["envelope_id"] as? String {
            task.send(.string("{\"envelope_id\":\"\(envelope)\"}")) { _ in }
        }

        switch frame["type"] as? String {
        case "hello":
            state = .live
            reconnectAttempt = 0
            reconnecting = false
            Diag.log("slack: socket live")
        case "disconnect":
            // Expected: Slack cycles connections deliberately.
            Diag.log("slack: disconnect — \(frame["reason"] as? String ?? "?")")
            socket = nil
            scheduleReconnect()
        default:
            guard let payload = frame["payload"] as? [String: Any],
                  let event = payload["event"] as? [String: Any] else { return }
            // Matched on the pair, not the name: the frame arrives as type "message"
            // with channel_type "im", never as "message.im".
            guard event["type"] as? String == "message",
                  event["channel_type"] as? String == "im" else { return }
            apply(event)
        }
    }

    private func apply(_ event: [String: Any]) {
        guard let channel = event["channel"] as? String else { return }
        let userID = event["user"] as? String ?? ""
        let body = (event["text"] as? String ?? "").replacingOccurrences(of: "\n", with: " ")
        let ts = Double(event["ts"] as? String ?? "") ?? Date().timeIntervalSince1970
        let mine = userID == me

        if let i = dms.firstIndex(where: { $0.id == channel }) {
            dms[i].lastText = body
            dms[i].lastTS = ts
            // Your own message is not something you need told about.
            if !mine, threadChannel != channel { dms[i].unread = true }
        } else {
            // A DM with someone not in the loaded list — first message from a new person.
            dms.append(DM(id: channel, userID: userID, name: names[userID] ?? userID,
                          lastText: body, lastTS: ts, unread: !mine))
            Task { await resolveNames(for: [userID]) }
        }
        sortDMs()

        if threadChannel == channel, let tsString = event["ts"] as? String {
            thread.append(SlackMessage(id: tsString, userID: userID,
                                       text: event["text"] as? String ?? "",
                                       ts: ts, mine: mine))
        }
        Diag.log("slack: message in \(channel) from \(mine ? "me" : name(for: userID))")
    }

    /// Exponential backoff, capped. Slack cycles connections on purpose, so reconnecting
    /// is the normal case rather than an error path.
    private func scheduleReconnect() {
        guard !reconnecting else { return }
        reconnecting = true
        reconnectAttempt = min(reconnectAttempt + 1, 6)
        let delay = pow(2.0, Double(reconnectAttempt - 1))
        Diag.log("slack: reconnecting in \(Int(delay))s")
        Task {
            try? await Task.sleep(for: .seconds(delay))
            reconnecting = false
            guard socket == nil else { return }
            state = .connecting
            await openSocket()
            // The socket was down, so anything that arrived meanwhile was missed.
            await loadDMs()
        }
    }

    var unreadCount: Int { dms.filter(\.unread).count }
}
