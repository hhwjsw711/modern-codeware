import Foundation
import FoundationModels

/// Classifies a spoken command into an action, on-device.
///
/// Uses `DynamicGenerationSchema` rather than `@Generable`: the macro plugin ships
/// with Xcode, not Command Line Tools, so the documented API is unavailable here.
/// The runtime equivalent works identically — don't "clean this up" into the macro
/// form without checking that Xcode is installed.
///
/// Measured: ~200ms per classification. Guided generation is not optional — asked
/// for plain text the model treats "go to slack" as a request it cannot fulfil and
/// apologises instead of classifying.
///
/// The context window is 4096 tokens, and a nested object schema with one String
/// property consumed 4091 of them. So this classifies with a flat `anyOf` and takes
/// the payload straight from the transcript rather than asking the model for it.
actor Router {
    enum Action: String, Sendable, CaseIterable {
        case goHome, goAgents, goSlack, goGithub, goBrowser
        case nextRepo, prevRepo, nextSession, prevSession
        case scrollDown, scrollUp
        case openSession
        case agentPrompt
    }

    private var schema: GenerationSchema?
    private(set) var available = false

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

    func prepare() {
        guard case .available = SystemLanguageModel.default.availability else {
            Diag.log("router: model unavailable")
            return
        }
        let root = DynamicGenerationSchema(
            name: "Action",
            description: "the single action this utterance requests",
            anyOf: Action.allCases.map(\.rawValue))
        schema = try? GenerationSchema(root: root, dependencies: [])
        available = schema != nil
        Diag.log("router: \(available ? "ready" : "schema build failed")")
    }

    private static let instructions = """
    Classify the utterance into one action.

    agentPrompt means it asks a question about code or content, or describes work \
    to do. Everything else is navigation.

    Examples:
    "what is failing on 6590" -> agentPrompt
    "summarise dimi's thread" -> agentPrompt
    "fix the retry logic" -> agentPrompt
    "show me the failing test" -> agentPrompt
    """

    /// Deterministic first, model second.
    ///
    /// Navigation is a small closed vocabulary, so matching it in code is exact,
    /// instant, and cannot be talked out of itself by phrasing. The model earned a
    /// wrong answer on "Can you go to Slack?" — the politeness made a movement look
    /// like a question, and no amount of instruction tuning makes a language model
    /// reliably ignore surface form.
    ///
    /// This is not a fallback in the silent-degradation sense: the split is fixed.
    /// Short utterances naming a destination always resolve here; everything else
    /// always goes to the model.
    /// The deterministic matcher alone — a crisp navigation phrase or nil. No model, so it
    /// never guesses. Used where a wrong guess is worse than no guess: on the Agents shelf a
    /// spoken task must reach the agent, not be read as "scroll down" by the flaky on-device
    /// classifier, so that path navigates only on an exact match and treats everything else
    /// as a task.
    nonisolated func navMatch(_ transcript: String) -> Action? { Self.match(transcript) }

    func classify(_ transcript: String) async -> Action? {
        if let matched = Self.match(transcript) {
            Diag.log("router: matched \(transcript.debugDescription) -> \(matched.rawValue)")
            return matched
        }
        guard let schema else { return nil }
        // A fresh session each time. Reusing one accumulates history against a
        // 4096-token window, and classification needs no memory of prior commands.
        let session = LanguageModelSession(instructions: Self.instructions)
        let started = Date()
        do {
            let reply = try await session.respond(to: transcript, schema: schema,
                                                  includeSchemaInPrompt: false)
            // A bare anyOf root comes back as a quoted string.
            let raw = String(describing: reply.content)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"' \n"))
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            Diag.log("router: \(ms)ms \(transcript.debugDescription) -> \(raw)")
            return Action(rawValue: raw)
        } catch {
            Diag.log("router: FAILED \(error)")
            return nil
        }
    }
}
