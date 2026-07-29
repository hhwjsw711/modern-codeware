import Foundation

/// Decides whether a spoken utterance is navigation, in code.
///
/// This used to be an on-device FoundationModels classifier. It was removed, not refactored:
/// it mis-read real tasks as navigation ("scroll down") and silently swallowed them, and no
/// amount of instruction tuning makes a language model reliably ignore surface form. The
/// vocabulary here is small and closed, so matching it exactly is instant and cannot be
/// talked out of itself by phrasing — a crisp phrase navigates, and everything else is the
/// agent's problem.
struct Router {
    enum Action: String, Sendable, CaseIterable {
        case goHome, goAgents, goSlack, goGithub, goBrowser
        case nextRepo, prevRepo, nextSession, prevSession
        case scrollDown, scrollUp
        case openSession
    }

    /// Politeness and filler carry no intent, so they are stripped before matching.
    private static func normalise(_ text: String) -> [String] {
        var t = text.lowercased()
        for phrase in ["can you", "could you", "would you", "please", "go ahead and",
                       "i want to", "let's", "lets", "hey", "now"] {
            t = t.replacingOccurrences(of: phrase, with: " ")
        }
        return t.components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }
    }

    /// The only entry point: a crisp navigation phrase, or nil for "not navigation".
    func navMatch(_ transcript: String) -> Action? { Self.match(transcript) }

    private static func match(_ transcript: String) -> Action? {
        let words = normalise(transcript)
        // Navigation is terse. A long utterance mentioning Slack is asking about
        // Slack, not asking to go there.
        guard (1...6).contains(words.count) else { return nil }
        let set = Set(words)

        let destinations: [(Action, Set<String>)] = [
            (.goSlack,   ["slack"]),
            (.goGithub,  ["github", "git", "prs", "pr"]),
            (.goAgents,  ["agents", "agent", "claude", "sessions"]),
            (.goHome,    ["home", "inbox"]),
            (.goBrowser, ["browser", "chrome", "web"]),
        ]
        if let hit = destinations.first(where: { !$0.1.isDisjoint(with: set) }) {
            return hit.0
        }

        let forward = !set.isDisjoint(with: ["next", "forward", "following"])
        let back = !set.isDisjoint(with: ["previous", "prev", "back", "last", "before"])
        let repoish = !set.isDisjoint(with: ["repo", "repository", "project", "shelf", "folder"])
        let sessionish = !set.isDisjoint(with: ["session", "chat", "card", "item", "one"])

        if forward, repoish { return .nextRepo }
        if back, repoish { return .prevRepo }
        if forward, sessionish || !repoish { return .nextSession }
        if back, sessionish || !repoish { return .prevSession }

        if !set.isDisjoint(with: ["scroll", "down"]), !set.contains("up") { return .scrollDown }
        if set.contains("up"), set.contains("scroll") { return .scrollUp }
        if set.contains("open"), sessionish || words.count <= 2 { return .openSession }

        return nil
    }
}
