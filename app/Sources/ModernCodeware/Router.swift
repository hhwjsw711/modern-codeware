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
    You classify one spoken utterance into exactly one action.

    Navigation actions are for plain movement around the interface: switching \
    section, moving between repositories or sessions, scrolling, opening the \
    highlighted item.

    Use agentPrompt for anything that asks a question, requests reasoning about \
    code or content, or describes work to be done. When in doubt prefer agentPrompt \
    — a misrouted question is recoverable, a misrouted navigation is not.
    """

    func classify(_ transcript: String) async -> Action? {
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
