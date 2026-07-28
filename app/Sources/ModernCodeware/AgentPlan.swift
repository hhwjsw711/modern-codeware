import Foundation

/// A sequence of UI actions produced by the agent for the screen in front of you.
///
/// Plan-then-execute, not an observe-loop: Claude is handed the target list once and
/// returns every step up front. That is a real limitation — nothing can branch on what
/// step 1 revealed, so "scroll until you find X" is out of scope — but it needs no
/// callback channel into Swift, and the plans this is actually for ("clear the box,
/// type hi, send") have all their targets visible from the start. The loop is a
/// strictly larger change and should wait until this shape is seen to fail.
struct AgentPlan: Decodable {
    /// Shown before anything runs, so the plan is reviewable as a plan rather than as
    /// a sequence of surprises.
    let note: String?
    let steps: [PlanStep]?
    /// Set instead of `steps` when the utterance was a question. Answered with
    /// Claude's own connectors rather than by driving the UI to read data, which is
    /// the screen-scraping D2 rejected.
    let answer: String?
}

enum PlanStep: Decodable {
    /// Index into the target snapshot the plan was built against — never a live
    /// index, since the tree is re-walked every 1.5s and the list reorders.
    case click(target: Int)
    case selectAll
    /// ⌘A then delete, because an empty composer is a two-step operation and asking
    /// the model to emit both invites it to emit only one.
    case clear
    case type(text: String)
    case key(String)

    private enum CodingKeys: String, CodingKey { case action, target, text, key }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let action = try c.decode(String.self, forKey: .action)
        switch action {
        case "click":     self = .click(target: try c.decode(Int.self, forKey: .target))
        case "selectAll": self = .selectAll
        case "clear":     self = .clear
        case "type":      self = .type(text: try c.decode(String.self, forKey: .text))
        case "key":       self = .key(try c.decode(String.self, forKey: .key))
        default:
            throw DecodingError.dataCorruptedError(forKey: .action, in: c,
                debugDescription: "unknown action '\(action)'")
        }
    }

    /// Human-readable, for the confirmation card. Labels come from the snapshot
    /// rather than the index, because "click 47" is not reviewable.
    func describe(against targets: [FreeMode.Target]) -> String {
        switch self {
        case .click(let i):
            let label = targets.indices.contains(i) ? targets[i].label : "target \(i)"
            return "click \u{201C}\(label)\u{201D}"
        case .selectAll:      return "select all"
        case .clear:          return "clear the field"
        case .type(let text): return "type \u{201C}\(text)\u{201D}"
        case .key(let k):     return "press \(k)"
        }
    }
}

extension PlanStep {
    /// Verbs that commit something another person will see, or that destroy data.
    ///
    /// Deliberately matched here rather than trusted from the model: a step's own
    /// claim about whether it is safe is exactly the claim you cannot verify, and the
    /// cost of being wrong is a half-heard sentence sent to a colleague.
    private static let committing = [
        "send", "submit", "post", "publish", "reply", "delete", "remove", "merge",
        "approve", "confirm", "archive", "leave", "unsend", "discard", "close",
    ]

    /// Whether this step needs Ⓐ before it runs. D10 says dictation never
    /// auto-submits; a plan ending in Send is auto-submitting by proxy, and the stakes
    /// are higher because the text reaches someone else's screen rather than a draft.
    func needsConfirmation(against targets: [FreeMode.Target]) -> Bool {
        switch self {
        case .key(let k):
            // Return in a composer is Send in most chat apps.
            return ["enter", "return"].contains(k.lowercased())
        case .click(let i):
            guard targets.indices.contains(i) else { return true }
            let label = targets[i].label.lowercased()
            return Self.committing.contains { label.contains($0) }
        case .selectAll, .clear, .type:
            // Reversible and confined to a field nobody else can see yet.
            return false
        }
    }
}
