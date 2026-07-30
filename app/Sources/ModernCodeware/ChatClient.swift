import Foundation
import Observation

/// One turn of the conversation, as the transcript sidecar reports it.
struct ChatTurn: Identifiable, Decodable, Hashable {
    let role: String        // "user" | "assistant"
    let text: String
    /// Tool calls made in this turn, already summarised to a name and target by the sidecar —
    /// and redacted there, because every screen action is a curl carrying a bearer token.
    let tools: [String]

    /// Index-free identity: the same prose can legitimately appear twice in a conversation
    /// ("yes"), so position has to be part of it. Assigned on load.
    var id: String { "\(role)-\(index)-\(text.prefix(24))" }
    var index: Int = 0

    var mine: Bool { role == "user" }

    private enum CodingKeys: String, CodingKey { case role, text, tools }
}

/// The continuous LT conversation, read back from Claude Code's own session store.
///
/// Deliberately not a second copy of the conversation. `AgentRun` holds only the live run's
/// events and clears them each time; the durable history already exists on disk because the CLI
/// writes it, and the SDK exposes `getSessionMessages` — so this reads the real thing rather
/// than accumulating a parallel log that could disagree with it.
@Observable
@MainActor
final class ChatClient {
    enum State: Equatable {
        case idle
        case loading
        case empty(String)
        case live
        case failed(String)
    }

    private(set) var state: State = .idle
    private(set) var turns: [ChatTurn] = []
    private(set) var total = 0
    private(set) var sessionId: String?

    private struct Response: Decodable {
        let sessionId: String
        let total: Int
        let turns: [ChatTurn]
    }

    /// Load the transcript for `id`. Cheap enough to call on every visit to the section: the
    /// sidecar reads one session, not all of them.
    func load(sessionId id: String?) async {
        guard let id, !id.isEmpty else {
            turns = []
            total = 0
            sessionId = nil
            state = .empty("No conversation yet — hold LT and say something.")
            return
        }
        // Keep what is on screen while refreshing; only show a spinner on a cold load.
        if turns.isEmpty { state = .loading }
        sessionId = id
        do {
            guard let script = Bundle.main.resourceURL?
                .appending(path: "sidecar/transcript.mjs") else {
                state = .failed("transcript sidecar missing from bundle"); return
            }
            let payload = try JSONSerialization.data(withJSONObject: ["sessionId": id])
            let data = try await AppModel.run(script: script, stdin: payload)
            let decoded = try JSONDecoder().decode(Response.self, from: data)
            turns = decoded.turns.enumerated().map { i, t in
                var t = t; t.index = i; return t
            }
            total = decoded.total
            state = turns.isEmpty
                ? .empty("This conversation has no messages yet.")
                : .live
            Diag.log("chat: \(turns.count) of \(total) turns for \(id.prefix(8))")
        } catch {
            // Keep any turns already on screen — a failed refresh should not blank a
            // conversation you were reading.
            if turns.isEmpty { state = .failed(error.localizedDescription) }
            Diag.log("chat: load failed — \(error.localizedDescription)")
        }
    }
}
