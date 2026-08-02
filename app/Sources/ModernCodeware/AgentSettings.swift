import Foundation
import Observation

/// The handful of agent settings worth changing from the couch, and the values they cycle through.
///
/// Cycling rather than picking from a list is the whole design: a radial sector answers "what is it
/// now, and give me the next one" in a single flick, with no submenu to open and nothing to aim at.
/// That only works if each list is SHORT and ordered the way you would actually walk it — cheapest
/// and fastest first, because that is the default you want to fall back to.
///
/// Persisted, because a setting that resets every launch is one you stop trusting and stop using.
@Observable
@MainActor
final class AgentSettings {
    /// CLI aliases, verified against `claude --model` help: it takes an alias for the latest model
    /// ('fable', 'opus', 'sonnet') or a full name. Ordered cheap-and-quick → heavy.
    static let models = ["haiku", "sonnet", "opus", "fable"]
    /// Verified against `claude --effort`: low, medium, high, xhigh, max.
    static let efforts = ["low", "medium", "high", "xhigh", "max"]
    /// Playback rate for the spoken answer. Starts at normal and steps up, because the reason to
    /// reach for this is always "get through it faster" — nobody has ever wanted an agent to talk
    /// more slowly. Stops at 2×: past that the words are still intelligible and the SENTENCES stop
    /// being, which is the wrong kind of fast for something you are listening to rather than
    /// skimming.
    static let speeds: [Double] = [1.0, 1.25, 1.5, 1.75, 2.0]

    private enum Key {
        static let model = "agent.model"
        static let effort = "agent.effort"
        static let speak = "agent.speak"
        static let swear = "agent.swear"
        static let speed = "agent.speed"
    }

    private(set) var model: String
    private(set) var effort: String
    /// Read the agent's prose aloud as it arrives. Off by default: speech is the one setting that
    /// changes the room rather than the screen, and a console that starts talking unprompted is
    /// startling in a way a wrong model tier is not.
    private(set) var speak: Bool
    /// Let the agent swear. Off by default and persisted like the rest — it changes nothing about
    /// what the agent DOES, only how it talks, which is why it is a setting and not a mode.
    private(set) var swear: Bool
    /// How fast the spoken answer plays back.
    private(set) var speed: Double

    init() {
        let d = UserDefaults.standard
        model = d.string(forKey: Key.model) ?? "sonnet"
        effort = d.string(forKey: Key.effort) ?? "medium"
        speak = d.bool(forKey: Key.speak)
        swear = d.bool(forKey: Key.swear)
        // `double(forKey:)` returns 0 for a key that was never written, and a rate of zero is
        // silence that looks like a setting. Anything outside the list falls back to normal.
        let stored = d.double(forKey: Key.speed)
        speed = Self.speeds.contains(stored) ? stored : 1.0
    }

    func cycleModel() {
        let i = Self.models.firstIndex(of: model) ?? 0
        model = Self.models[(i + 1) % Self.models.count]
        UserDefaults.standard.set(model, forKey: Key.model)
        Diag.log("settings: model → \(model)")
    }

    func cycleEffort() {
        let i = Self.efforts.firstIndex(of: effort) ?? 0
        effort = Self.efforts[(i + 1) % Self.efforts.count]
        UserDefaults.standard.set(effort, forKey: Key.effort)
        Diag.log("settings: effort → \(effort)")
    }

    func toggleSpeak() {
        speak.toggle()
        UserDefaults.standard.set(speak, forKey: Key.speak)
        Diag.log("settings: speak → \(speak)")
    }

    func cycleSpeed() {
        let i = Self.speeds.firstIndex(of: speed) ?? 0
        speed = Self.speeds[(i + 1) % Self.speeds.count]
        UserDefaults.standard.set(speed, forKey: Key.speed)
        Diag.log("settings: speed → \(speed)x")
    }

    func toggleSwear() {
        swear.toggle()
        UserDefaults.standard.set(swear, forKey: Key.swear)
        Diag.log("settings: swear → \(swear)")
    }
}
