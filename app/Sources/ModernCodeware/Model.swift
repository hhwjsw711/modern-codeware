import AppKit
import Foundation
import Observation

/// One Claude Code session, as reported by `listSessions()` in the sidecar.
struct Session: Identifiable, Decodable, Hashable {
    let sessionId: String
    let summary: String
    let lastModified: Double
    let cwd: String
    let lastText: String
    let turns: Int
    let tools: Int

    var id: String { sessionId }
    var title: String { summary.isEmpty ? "Untitled session" : summary }
    var project: String {
        let name = URL(fileURLWithPath: cwd).lastPathComponent
        return name.isEmpty ? "—" : name
    }
    var modified: Date { Date(timeIntervalSince1970: lastModified / 1000) }

    /// Recency only. Live run state ("running", "needs you") requires the
    /// streaming integration — deliberately not faked here.
    var isRecent: Bool { Date().timeIntervalSince(modified) < 600 }

    /// Turn and tool counts separate real work from throwaway prompts — a
    /// two-turn zero-tool session is almost always noise.
    var activity: String {
        tools > 0 ? "\(turns) turns · \(tools) tools" : "\(turns) turns"
    }
    var looksSubstantial: Bool { turns > 4 }

    var relative: String {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f.localizedString(for: modified, relativeTo: Date())
    }
}

/// Sessions grouped by repo. Codex groups its sidebar by project and it is the
/// right unit here too — you think in repos, not in a flat recency list.
struct ProjectGroup: Identifiable, Hashable {
    let project: String
    let sessions: [Session]
    var id: String { project }
}

/// One open pull request of yours, as `gh search prs --json …` reports it. The
/// gh CLI is the data source rather than a stored token: it is already
/// authenticated on this machine, so Swift never handles a credential — the same
/// reasoning that keeps the Agent SDK behind a sidecar.
struct PullRequest: Identifiable, Decodable, Hashable {
    struct Repo: Decodable, Hashable {
        let name: String
        let nameWithOwner: String
    }
    let number: Int
    let title: String
    let url: String
    let updatedAt: String
    let isDraft: Bool
    let repository: Repo

    var id: String { url }
    var repo: String { repository.nameWithOwner }
    var repoShort: String { repository.name }
    var updated: Date { ISO8601DateFormatter().date(from: updatedAt) ?? .distantPast }

    var relative: String {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f.localizedString(for: updated, relativeTo: Date())
    }
}

/// Pull requests grouped by repo — the GitHub section's answer to ProjectGroup, so
/// it renders through the same shelf-of-cards layout.
struct PRGroup: Identifiable, Hashable {
    let repo: String
    let prs: [PullRequest]
    var id: String { repo }
}

enum Section: String, CaseIterable, Identifiable {
    case agents, slack, github, linear, browser
    var id: String { rawValue }
    var label: String {
        switch self {
        case .agents: "Agents"; case .slack: "Slack"
        case .github: "GitHub"; case .linear: "Linear"; case .browser: "Browser"
        }
    }
    /// SF Symbol shown until a real brand mark is dropped into `icons/`.
    /// Apple ships console logos (`logo.xbox`) but not third-party trademarks,
    /// so GitHub / Slack / Chrome / Claude need supplied assets.
    var symbol: String {
        switch self {
        case .agents: "sparkles"
        case .slack: "bubble.left.and.bubble.right"
        case .github: "arrow.triangle.branch"
        case .linear: "list.bullet.rectangle"
        case .browser: "globe"
        }
    }

    /// Filename in `icons/` (PDF preferred — vector and template-tintable).
    /// nil means this section is meant to use the system symbol permanently.
    var brandAsset: String? {
        switch self {
        case .agents: "claude.svg"
        // Extracted from the locally installed Slack.app rather than a mirror —
        // Slack had their mark pulled from Simple Icons, so this comes from
        // software already licensed on this machine. See icons/README.md.
        case .slack: "slack.png"
        case .github: "github.svg"
        case .linear: "linear.svg"
        case .browser: "chrome.svg"
        }
    }
    /// Always nil now. Every badge that exists is real and comes from the model via
    /// `badge(for:)`; the placeholder `3` on Slack survived long enough to be mistaken
    /// for an unread count, which is exactly the harm a decorative number does.
    var badge: Int? { nil }
}

/// Which push-to-talk surface is live. Command and dictate are deliberately
/// different surfaces in different places — pressing the wrong trigger is the
/// main failure mode, and position distinguishes them more reliably than colour.
enum SlackColumn { case activity, dms }

enum VoiceMode: Equatable {
    case idle
    case command            // LT — acts on the app
    case dictate            // RT — fills a field
    case parsed(String)     // LT released: show what it understood, then act
}

@Observable
@MainActor
final class AppModel {
    var sessions: [Session] = []
    var groups: [ProjectGroup] = []
    var groupIndex = 0
    var itemIndex = 0
    var section: Section = .agents
    var loadError: String?
    var padConnected = false

    /// GitHub section. Its own selection indices rather than sharing the session
    /// ones, so switching tabs does not scramble where the ring sits on the other.
    var prGroups: [PRGroup] = []
    var prError: String?
    var prLoading = false
    var prGroupIndex = 0
    var prItemIndex = 0

    var voiceMode: VoiceMode = .idle
    /// Raw analog trigger travel, 0…1, for 1:1 indicator tracking.
    var triggerPressure: Float = 0
    /// Dictated text awaiting Ⓐ. Never auto-sent: a misheard prompt costs a
    /// whole agent turn, and a misheard Slack reply reaches a person.
    var draft: String = ""

    /// Reading-surface scroll offset in points. Driven by the left stick rather
    /// than by SwiftUI's own scrolling, which a controller cannot reach.
    var readingScroll: CGFloat = 0
    var readingExtent: CGFloat = 0     // content height minus viewport
    /// A conversation opens at its newest message, and stays there as messages arrive —
    /// until you scroll away, at which point holding position is the whole point of
    /// having scrolled. Re-pins if you come back to the bottom.
    var pinnedToBottom = true
    /// Measured, not fixed — the hero sizes to its message.
    var heroHeight: CGFloat = 200
    private var stickY: Float = 0
    private var rightX: Float = 0
    private var rightY: Float = 0
    private var cursorDriver: Timer?
    private var scroller: Timer?
    private var stickRepeat: Timer?
    /// Parsed markdown, keyed by session. Built once per load so navigating never
    /// parses on the main thread mid-animation.
    private var heroPreviews: [String: AttributedString] = [:]
    private var cardPreviews: [String: AttributedString] = [:]

    /// Injected so the trigger state machine can drive capture on edges only.
    var voice: VoiceInput?
    let router = Router()
    var routing = false
    let free = FreeMode()
    let slack = SlackClient()
    let linear = LinearClient()
    let agentRun = AgentRun()
    /// Linear's own selection, for the same reason GitHub and Slack keep theirs.
    var linearGroupIndex = 0
    var linearItemIndex = 0
    /// Which DM the ring is on. Its own index for the same reason GitHub has one:
    /// switching sections should not scramble where you were in the other.
    var slackIndex = 0
    var activityIndex = 0
    /// Mentions and DMs are two columns, side by side rather than behind a toggle: the
    /// point of an inbox is seeing at a glance whether anything wants you, and a hidden
    /// list cannot do that.
    var slackColumn: SlackColumn = .dms

    /// Apps a section hands off to. Slack and Browser have no page of our own, so
    /// the honest behaviour is to drive the real app rather than show an empty tab.
    private static let handoff: [Section: String] = [
        .browser: "com.google.Chrome",
    ]

    var current: Session? {
        guard groups.indices.contains(groupIndex) else { return nil }
        let items = groups[groupIndex].sessions
        return items.indices.contains(itemIndex) ? items[itemIndex] : nil
    }

    var focusedGroup: ProjectGroup? {
        groups.indices.contains(groupIndex) ? groups[groupIndex] : nil
    }

    var focusedPRGroup: PRGroup? {
        prGroups.indices.contains(prGroupIndex) ? prGroups[prGroupIndex] : nil
    }
    var currentPR: PullRequest? {
        guard let g = focusedPRGroup else { return nil }
        return g.prs.indices.contains(prItemIndex) ? g.prs[prItemIndex] : nil
    }

    /// Live badge counts. GitHub is the number of open PRs; the rest fall back to
    /// the enum's placeholders until they have a real source.
    func badge(for section: Section) -> Int? {
        if section == .github {
            let n = prGroups.reduce(0) { $0 + $1.prs.count }
            return n > 0 ? n : nil
        }
        if section == .slack {
            let n = slack.unreadCount
            return n > 0 ? n : nil
        }
        return section.badge
    }

    /// Left/right within a shelf. Dispatches on the section so the same bumper
    /// works whether the shelves hold sessions or pull requests.
    func moveItem(_ delta: Int) {
        // Slack is a flat list, so horizontal movement has nothing to traverse. Left and
        // right close the thread rather than doing nothing, which is what a controller
        // user tries next when a card opens something.
        if section == .slack {
            // Left closes an open thread; otherwise horizontal switches column, which is
            // the same axis the shelves use for "move sideways between peers".
            if slack.threadChannel != nil {
                if delta < 0 { slack.closeThread() }
                return
            }
            slackColumn = delta < 0 ? .activity : .dms
            return
        }
        if section == .github {
            guard let g = focusedPRGroup, !g.prs.isEmpty else { return }
            prItemIndex = min(max(prItemIndex + delta, 0), g.prs.count - 1)
            return
        }
        if section == .linear {
            guard linear.groups.indices.contains(linearGroupIndex) else { return }
            let issues = linear.groups[linearGroupIndex].issues
            guard !issues.isEmpty else { return }
            linearItemIndex = min(max(linearItemIndex + delta, 0), issues.count - 1)
            return
        }
        guard let g = focusedGroup, !g.sessions.isEmpty else { return }
        itemIndex = min(max(itemIndex + delta, 0), g.sessions.count - 1)
        resetReadingScroll()
    }

    /// Up/down between shelves. Clamps the column so a short shelf does not leave
    /// focus pointing past its end.
    func moveGroup(_ delta: Int) {
        if section == .slack {
            // Inside a thread the vertical axis belongs to reading it, not to leaving it.
            guard slack.threadChannel == nil else { return }
            switch slackColumn {
            case .dms:
                guard !slack.dms.isEmpty else { return }
                slackIndex = min(max(slackIndex + delta, 0), slack.dms.count - 1)
            case .activity:
                guard !slack.activity.isEmpty else { return }
                activityIndex = min(max(activityIndex + delta, 0), slack.activity.count - 1)
            }
            resetReadingScroll()
            return
        }
        if section == .github {
            guard !prGroups.isEmpty else { return }
            prGroupIndex = min(max(prGroupIndex + delta, 0), prGroups.count - 1)
            prItemIndex = min(prItemIndex, max(prGroups[prGroupIndex].prs.count - 1, 0))
            return
        }
        if section == .linear {
            guard !linear.groups.isEmpty else { return }
            linearGroupIndex = min(max(linearGroupIndex + delta, 0), linear.groups.count - 1)
            linearItemIndex = min(linearItemIndex, max(linear.groups[linearGroupIndex].issues.count - 1, 0))
            return
        }
        guard !groups.isEmpty else { return }
        groupIndex = min(max(groupIndex + delta, 0), groups.count - 1)
        itemIndex = min(itemIndex, max(groups[groupIndex].sessions.count - 1, 0))
        resetReadingScroll()
    }

    /// Set when an LT hold was spent on a window-tiling chord rather than speech, so the
    /// transcript that arrives on release is discarded instead of fired at the agent as an
    /// empty command. Reset at the start of each hold.
    private var macroDuringHold = false

    func trigger(_ kind: PadTrigger, pressure: Float, engaged: Bool) {
        triggerPressure = pressure
        switch (kind, engaged) {
        case (.talk, true):
            if voiceMode != .command {
                macroDuringHold = false
                voiceMode = .command
                voice?.beginDictation(isCommand: true)
            }
        case (.talk, false):
            if voiceMode == .command {
                voice?.endDictation()
                // Straight to idle so the transcribing state shows immediately.
                //
                // This previously flashed a placeholder "(router not wired yet)"
                // for 1.4s before transcription appeared. Announcing a state that
                // does not exist yet is worse than not announcing it: it delayed
                // real feedback to display a lie. `.parsed` stays in the enum for
                // when the router can populate it with an actual intent, per §8 —
                // show what was understood before acting.
                voiceMode = .idle
            }
        case (.dictate, true):
            if voiceMode != .dictate { voiceMode = .dictate; voice?.beginDictation() }
        case (.dictate, false):
            if voiceMode == .dictate { voiceMode = .idle; voice?.endDictation() }
        }
    }

    func clearDraft() { draft = "" }

    /// Ⓐ/Ⓑ captions. Derived here so the label and the behaviour come from one place
    /// and cannot drift; the view holds no logic about it.
    /// A Slack thread outranks free mode here: if a thread is open on our own page, the
    /// only sensible destination for dictated text is that conversation.
    var slackReplyTarget: String? {
        section == .slack && !free.active ? slack.threadChannel : nil
    }
    var confirmTitle: String {
        if slackReplyTarget != nil { return "Send" }
        return free.active ? "Enter" : "Copy"
    }
    var dismissTitle: String {
        if slackReplyTarget != nil { return "Cancel" }
        return free.active ? "Discard" : "Clear"
    }

    /// Footer captions. Ⓐ means "confirm the transcript" only while one is up;
    /// otherwise it opens the focused session. Ⓑ has nothing to dismiss until then, so
    /// the footer hid a working binding behind a caption for a dead one.
    var footerConfirmTitle: String { transcriptActionable ? confirmTitle : "Open" }
    var showsDismissHint: Bool { transcriptActionable }

    /// A settled transcript is on screen and therefore owns Ⓐ/Ⓑ. Mid-utterance and
    /// mid-transcription there is nothing to act on yet.
    var transcriptActionable: Bool {
        guard let voice, voiceMode == .idle else { return false }
        return voice.asrState != .transcribing && !voice.liveText.isEmpty
    }

    /// Ⓐ. A command has already run by the time it lands here, so this only ever
    /// confirms a dictated draft.
    func confirmTranscript() {
        guard let text = voice?.liveText, !text.isEmpty else { return }
        // Copy always, then in free mode also push ⌘V at whatever holds focus.
        //
        // Deliberately does not predict whether the target can accept text. It tried
        // to, by inspecting the role, and Slack's composer reports no text role at
        // all — so the prediction was wrong exactly where it mattered. Since the copy
        // cannot fail, attempting the paste is pure upside: when it lands you have
        // typed, and when it does not the text is still on the clipboard and Ⓨ will
        // put it in later. One label, one behaviour, nothing classified.
        //
        // The paste goes to *keyboard* focus, which is not necessarily the ring —
        // click into a field with Ⓐ first and the two agree.
        // Sending reaches another person, so it happens only on this press and only with
        // the text visible on screen — D10, in the case where it matters most.
        if let channel = slackReplyTarget {
            Task {
                if await slack.send(text, to: channel) { voice?.liveText = "" }
            }
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        if free.active { free.pasteClipboard() }
        voice?.liveText = ""
        resetReadingScroll()
    }

    /// Ⓑ.
    func dismissTranscript() {
        voice?.liveText = ""
        resetReadingScroll()
    }

    /// Routed while free mode is active: the pad drives the other app, not our
    /// shelves. Exiting is the one thing that must always work, so ☰ is handled
    /// before anything else.
    /// Right stick → pointer. Deflection sets speed rather than position, so small
    /// pushes are precise and full deflection crosses the screen; squared so the low end
    /// stays fine-grained without making the top end sluggish.
    func rightStick(_ x: Float, _ y: Float) {
        rightX = x
        rightY = y
        let deadzone: Float = 0.16
        let live = abs(x) > deadzone || abs(y) > deadzone
        guard live else {
            cursorDriver?.invalidate()
            cursorDriver = nil
            return
        }
        // No free-mode gate: the right stick moves the pointer over any app, ours included,
        // so pointing works the same whether or not free mode is engaged.
        guard cursorDriver == nil else { return }
        cursorDriver = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let dx = self.rightX, dy = self.rightY
                guard abs(dx) > deadzone || abs(dy) > deadzone else {
                    self.cursorDriver?.invalidate(); self.cursorDriver = nil; return
                }
                let speed: CGFloat = 22
                self.free.moveCursor(dx: CGFloat(dx * abs(dx)) * speed,
                                     // Stick up is +1; screen y grows downward.
                                     dy: CGFloat(-dy * abs(dy)) * speed)
            }
        }
    }

    func padIntent(_ intent: PadIntent) -> Bool {
        // A settled transcript owns the face buttons wherever it appears — the same
        // rule a decision card follows. Without this, free mode swallowed Ⓐ/Ⓑ and
        // sent them to the AX target instead, so the Copy/Clear captions on screen
        // were describing something that could not happen.
        // An answer on screen owns Ⓑ: it is the reply to something you asked, and the
        // ring is behind it.
        // A live agent run owns the screen: Ⓑ cancels it while working, or clears it once
        // done. Nothing else happens underneath — you are watching one thing.
        if agentRun.running || agentRun.finished {
            if intent == .back { agentRun.running ? agentRun.cancel() : agentRun.dismiss() }
            return true
        }
        if agentAnswer != nil, intent == .back { agentAnswer = nil; return true }
        // A held plan step outranks everything: it is a question already on screen, and
        // the whole point of holding was that nothing else happens until it is answered.
        if let held = free.pendingPlan {
            switch intent {
            case .select:
                Task {
                    if let next = await free.confirmPendingStep() {
                        agentNote = "\(held.plan.note) — Ⓐ to \(next.describe(against: free.planSnapshot))"
                    } else {
                        agentNote = nil
                    }
                }
                return true
            case .back:
                free.cancelPlan()
                agentNote = nil
                return true
            default: return true   // no wandering off mid-plan
            }
        }
        // The switcher owns Ⓐ/Ⓑ while it is up, for the same reason a decision card
        // does: it is a choice already on screen, and nothing else should happen until
        // it is answered or dismissed.
        if free.switcherOpen {
            switch intent {
            case .select: free.commitSwitcher()
            case .back:   free.closeSwitcher()
            case .sectionPrev, .left:  free.cycleApp(-1)
            case .sectionNext, .right: free.cycleApp(1)
            case .menu:   free.closeSwitcher(); exitFreeMode()
            default: break
            }
            return true
        }
        // A thread owns Ⓑ before free mode does: it is the innermost thing open.
        if section == .slack, slack.threadChannel != nil, intent == .back, !free.active {
            slack.closeThread()
            return true
        }
        if transcriptActionable {
            switch intent {
            case .select: confirmTranscript(); return true
            case .back:   dismissTranscript(); return true
            default: break
            }
        }
        // LT held turns the D-pad into window tiling for the frontmost window — ← left half,
        // → right half, ↑ fill — and this runs BEFORE the free-mode guard, so it also tiles
        // our own window when Modern Codeware itself is in front. A chord: the ring's own
        // ←→↑↓ still work when LT is not held. The hold is marked used so its transcript is
        // discarded rather than sent to the agent as an empty command on release.
        if voiceMode == .command {
            switch intent {
            case .left:  free.tileFocusedWindow(.left);  macroDuringHold = true; return true
            case .right: free.tileFocusedWindow(.right); macroDuringHold = true; return true
            case .up:    free.tileFocusedWindow(.full);  macroDuringHold = true; return true
            // Down is reserved — consumed so it does not move the ring mid-chord, but it
            // tiles nothing until there is a fourth position worth binding.
            case .down:  macroDuringHold = true; return true
            default: break
            }
        }
        // The manual cursor owns the face buttons wherever it is active, ours app included:
        // Ⓐ clicks at the pointer, and the D-pad returns to normal navigation (falling
        // through, so on our own shelves it still moves focus). Runs before the free-mode
        // guard so it is not limited to other apps.
        if free.cursorMode {
            switch intent {
            case .select: free.clickCursor(); return true
            case .left, .right, .up, .down: free.exitCursorMode()   // then fall through to nav
            default: break
            }
        }
        guard free.active else { return false }
        switch intent {
        case .menu:  exitFreeMode()
        case .left:  free.move(.left)
        case .right: free.move(.right)
        case .up:    free.move(.up)
        case .down:  free.move(.down)
        // Ⓐ acts on whatever is actually aiming: the pointer when it is being driven
        // by hand, the ring otherwise.
        case .select: free.cursorMode ? free.clickCursor() : free.press()
        case .back:  free.back()
        case .paste: free.pasteClipboard()
        case .freeMode: exitFreeMode()
        // In free mode the bumpers switch apps rather than our sections — the ring
        // follows whatever comes forward, so this is ⌘-Tab for the couch.
        case .sectionPrev: free.cycleApp(-1)
        case .sectionNext: free.cycleApp(1)
        }
        return true
    }

    // MARK: Agent plans

    /// What the agent is doing or waiting on, shown in free mode. A plan you cannot
    /// read is a plan you cannot meaningfully confirm.
    var agentNote: String?
    /// A spoken-style answer from the agent. Held until Ⓑ so it can be read at leisure
    /// — it is the reply to a question, not a status line.
    var agentAnswer: String?

    private struct PlanRequest: Encodable {
        struct Target: Encodable { let i: Int; let role: String; let label: String }
        let app: String
        let utterance: String
        let targets: [Target]
    }

    /// Compound intent aimed at the screen: "clear this and say hi, then send".
    ///
    /// Only reached when the deterministic matcher and the on-device router both
    /// declined, so the fast paths keep their latency and this pays the round trip
    /// only when it is actually a compound instruction — the rule from the README.
    func askAgent(_ utterance: String) {
        guard !utterance.isEmpty else { return }
        // A question needs no screen. Only freeze targets when there is a screen to act
        // on, so "what did Alex say" works from the agents page too.
        let snapshot = free.active ? free.beginPlanning() : []
        agentAnswer = nil
        agentNote = "Thinking…"

        // Labelled targets only, and capped: the list is the bulk of the prompt, and an
        // unlabelled element is one the model cannot refer to or reason about anyway.
        let listed = snapshot.enumerated()
            .filter { !$0.element.label.isEmpty }
            .prefix(120)
            .map { PlanRequest.Target(i: $0.offset, role: $0.element.role, label: $0.element.label) }

        Task {
            do {
                let payload = try JSONEncoder().encode(
                    PlanRequest(app: free.appName, utterance: utterance, targets: Array(listed)))
                guard let script = Bundle.main.resourceURL?.appending(path: "sidecar/plan.mjs") else {
                    agentNote = "plan sidecar missing from bundle"; free.cancelPlan(); return
                }
                let data = try await Self.run(script: script, stdin: payload)
                let plan = try JSONDecoder().decode(AgentPlan.self, from: data)
                if let answer = plan.answer, !answer.isEmpty {
                    agentAnswer = answer
                    agentNote = nil
                    free.cancelPlan()
                    return
                }
                guard let steps = plan.steps, !steps.isEmpty else {
                    agentNote = plan.note ?? "nothing to do"
                    free.cancelPlan()
                    return
                }
                let note = plan.note ?? "plan"
                if let held = await free.runPlan(plan) {
                    agentNote = "\(note) — Ⓐ to \(held.describe(against: free.planSnapshot))"
                } else {
                    agentNote = note
                }
            } catch {
                agentNote = error.localizedDescription
                free.cancelPlan()
            }
        }
    }

    /// A spoken task, dispatched. On Agents with a focused session it becomes a live
    /// agentic run in that session's repo; elsewhere it stays the read-only answer path,
    /// which cannot edit anything.
    /// LT talks to one continuous agent, wherever you are. Once a run has reported a session
    /// it resumes that, in the directory it ran in, so every command is the next turn of the
    /// same chat. The first command has no thread yet, so it opens one in the focused
    /// session's repo — or the most recent one — which is a real git repo the agent can work
    /// in, never a bare home directory.
    private func dispatchAgent(_ text: String) {
        let cwd = agentRun.lastCwd
            ?? current?.cwd
            ?? groups.first?.sessions.first?.cwd
            ?? NSHomeDirectory()
        agentRun.start(prompt: text, cwd: cwd, sessionId: agentRun.lastSessionId)
        voice?.liveText = ""
    }

    func handleTranscript(_ text: String, wasCommand: Bool) {
        // Dictation waits for Ⓐ — including in free mode, which used to insert
        // straight into the other app. That broke D10 in the one place it matters
        // most, since the text lands in someone else's document, and it also meant
        // the transcript cleared itself before you could read it back.
        guard wasCommand else { return }
        // A hold spent tiling windows produces no command — drop whatever audio it caught
        // rather than firing an empty prompt at the agent.
        if macroDuringHold {
            macroDuringHold = false
            voice?.liveText = ""
            return
        }
        // Nothing said (or only noise): also not a command. Guards the agent against an
        // empty prompt regardless of how the hold ended.
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            voice?.liveText = ""
            return
        }
        // One rule everywhere, decided in code rather than by the flaky on-device model:
        // a crisp navigation phrase navigates; everything else is the continuous agent.
        //
        // Navigation only applies at home — in free mode the D-pad drives the app in front,
        // so LT there is always talk, never "scroll". The model classifier is gone from this
        // path: it was mishearing tasks as "scroll down" and swallowing them, which is
        // exactly the silent failure that made the agent look broken.
        if !free.active, let nav = router.navMatch(text) {
            perform(nav)
            voice?.liveText = ""
            return
        }
        // No coming home: the agent run renders in the always-up global panel, floating over
        // whatever is in front, so talking to it never has to steal the foreground.
        dispatchAgent(text)
    }

    private func perform(_ action: Router.Action) {
        switch action {
        // Agents *is* the landing page now. Home was in the bar without a page behind
        // it, which made the one binding that must always work lead somewhere blank.
        case .goHome:      select(.agents)
        case .goAgents:    select(.agents)
        case .goSlack:     select(.slack)
        case .goGithub:    select(.github)
        case .goBrowser:   select(.browser)
        case .nextRepo:    moveGroup(1)
        case .prevRepo:    moveGroup(-1)
        case .nextSession: moveItem(1)
        case .prevSession: moveItem(-1)
        case .scrollDown:  readingScroll = min(readingScroll + 120, readingExtent)
        case .scrollUp:    readingScroll = max(readingScroll - 120, 0)
        case .openSession: break     // no chat page to open yet
        // Was `break`, which silently turned every recognised agent instruction into
        // dictation: the text sat in the overlay and Ⓐ pasted it. The router's whole
        // job per D11 is deciding local action vs pass to the agent, so the pass has
        // to actually happen.
        case .agentPrompt: dispatchAgent(voice?.liveText ?? "")
        }
    }

    /// A stick held at full deflection emits no further events, so scrolling has to
    /// be applied per frame rather than per event.
    /// In free mode the stick scrolls the other app, matching what it does here —
    /// D-pad moves selection, stick scrolls. Making it step the ring double-booked
    /// the D-pad's job and left scrolling with no control at all.
    private func leftStickFree(_ y: Float) {
        let deadzone: Float = 0.18
        guard abs(y) > deadzone else { stickRepeat?.invalidate(); stickRepeat = nil; return }
        guard stickRepeat == nil else { return }
        stickRepeat = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, abs(self.stickY) > deadzone else {
                    self?.stickRepeat?.invalidate(); self?.stickRepeat = nil; return
                }
                // Squared for precision near centre, same curve as in-app scrolling.
                let v = self.stickY
                self.free.scroll(by: Int(v * abs(v) * 34))
            }
        }
    }

    func leftStick(_ y: Float) {
        stickY = y
        if free.active { leftStickFree(y); return }
        let deadzone: Float = 0.18
        let wasActive = stickY != 0
        stickY = abs(y) < deadzone ? 0 : y
        if (stickY != 0) != wasActive {
            Diag.log("stick: \(stickY == 0 ? "released" : "engaged y=\(stickY)") extent=\(Int(readingExtent)) scroll=\(Int(readingScroll))")
        }
        if stickY == 0 {
            scroller?.invalidate(); scroller = nil
            return
        }
        guard scroller == nil else { return }
        scroller = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.stickY != 0 else { return }
                // Squared response: precise near centre, fast at full deflection.
                // Negated because GameController reports up as positive y, so
                // pushing up was scrolling down.
                let v = -self.stickY
                let speed = CGFloat(v * abs(v)) * 26
                if Int(self.readingScroll) % 60 == 0 {
                    Diag.log("stick: raw=\(String(format: "%.2f", self.stickY)) speed=\(Int(speed)) scroll=\(Int(self.readingScroll))/\(Int(self.readingExtent))")
                }
                self.readingScroll = min(max(self.readingScroll + speed, 0), self.readingExtent)
                // Scrolling away releases the pin; arriving back at the bottom restores
                // it, so a conversation you have caught up on keeps following new
                // messages without a second gesture.
                self.pinnedToBottom = self.readingScroll >= self.readingExtent - 2
            }
        }
    }

    func resetReadingScroll() { readingScroll = 0 }

    func preview(for session: Session?) -> AttributedString {
        guard let session else { return AttributedString() }
        return heroPreviews[session.id] ?? AttributedString(session.lastText)
    }

    func cardPreview(for session: Session) -> AttributedString {
        cardPreviews[session.id] ?? AttributedString()
    }

    private func buildPreviews() {
        heroPreviews.removeAll(keepingCapacity: true)
        cardPreviews.removeAll(keepingCapacity: true)
        for s in sessions where !s.lastText.isEmpty {
            heroPreviews[s.id] = MarkdownPreview.inline(s.lastText, limit: 4000)
            cardPreviews[s.id] = MarkdownPreview.inline(s.lastText, limit: 180)
        }
    }

    private func regroup() {
        groups = Dictionary(grouping: sessions, by: \.project)
            .map { ProjectGroup(project: $0.key,
                                sessions: $0.value.sorted { $0.lastModified > $1.lastModified }) }
            // Most recently active repo first, so the shelf you want is on top.
            .sorted { ($0.sessions.first?.lastModified ?? 0) > ($1.sessions.first?.lastModified ?? 0) }
        groupIndex = 0
        itemIndex = 0
    }

    func cycleSection(_ delta: Int) {
        let all = Section.allCases
        guard let i = all.firstIndex(of: section) else { return }
        select(all[(i + delta + all.count) % all.count])
    }

    func select(_ target: Section) {
        section = target
        if let bundleID = Self.handoff[target] {
            free.activate(bundleID: bundleID)
        } else if free.active {
            exitFreeMode()
        }
        // Landing on GitHub re-pulls, so the list is current each time you open it
        // rather than frozen at launch.
        if target == .github { Task { await loadPRs() } }
        if target == .linear { Task { await linear.load() } }
    }

    /// Ⓐ, dispatched by section: a session opens in Claude, a PR opens in the
    /// browser. The one face button means "act on what's focused" everywhere.
    func openSelection() {
        switch section {
        case .github: openCurrentPR()
        case .slack:  slackColumn == .dms ? openCurrentDM() : openCurrentActivity()
        case .linear: openCurrentIssue()
        default:      openCurrentSession()
        }
    }

    var currentDM: DM? {
        slack.dms.indices.contains(slackIndex) ? slack.dms[slackIndex] : nil
    }

    /// Ⓐ on a DM card opens the thread; Ⓐ again does nothing, since there is no send
    /// path yet — writing needs `chat:write`, which was deliberately not requested.
    func openCurrentDM() {
        guard slack.threadChannel == nil, let dm = currentDM else { return }
        pinnedToBottom = true
        readingScroll = 0
        Task { await slack.openThread(dm.id) }
    }

    /// Called from the reading surface as its content measures. Pinning has to happen here
    /// rather than at open time: the extent is not known until after layout, so setting
    /// the offset when the thread loads would set it against a stale zero.
    func reportReadingExtent(_ extent: CGFloat) {
        readingExtent = extent
        if pinnedToBottom { readingScroll = extent }
    }

    var currentActivity: Activity? {
        slack.activity.indices.contains(activityIndex) ? slack.activity[activityIndex] : nil
    }

    /// Ⓐ on an activity item. Handed to Slack — there is no thread reader of our own, and
    /// jumping straight to the thread is what you want anyway. `message=<rootTs>` lands on
    /// the thread root rather than the channel bottom.
    func openCurrentActivity() {
        guard let item = currentActivity, !slack.teamID.isEmpty else { return }
        let link = "slack://channel?team=\(slack.teamID)&id=\(item.channelID)"
            + "&message=\(item.rootTsRaw)"
        guard let url = URL(string: link) else { return }
        Diag.log("slack: opening thread in #\(item.channelName)")
        NSWorkspace.shared.open(url)
    }

    var currentIssue: LinearIssue? {
        guard linear.groups.indices.contains(linearGroupIndex) else { return nil }
        let issues = linear.groups[linearGroupIndex].issues
        return issues.indices.contains(linearItemIndex) ? issues[linearItemIndex] : nil
    }

    /// Ⓐ on an issue. Handed to Linear.app — there is no issue reader of our own yet, and
    /// the https URL opens the desktop app when it is installed. Free mode then carries the
    /// pad into it, the same handoff a session gets.
    func openCurrentIssue() {
        guard let issue = currentIssue, let url = URL(string: issue.url) else { return }
        Diag.log("linear: opening \(issue.id)")
        NSWorkspace.shared.open(url)
        Task {
            try? await Task.sleep(for: .milliseconds(900))
            free.activate(bundleID: "com.linear")
        }
    }

    /// Ⓨ on a DM. Our reader cannot reply — `chat:write` was deliberately not requested —
    /// so handing the conversation to Slack proper is the honest way to act on one.
    func openDMInSlack() {
        guard section == .slack else { return }
        let channel = slack.threadChannel ?? currentDM?.id
        guard let channel, !slack.teamID.isEmpty,
              let url = URL(string: "slack://channel?team=\(slack.teamID)&id=\(channel)")
        else { return }
        Diag.log("slack: handing \(channel) to Slack.app")
        NSWorkspace.shared.open(url)
    }

    /// Ⓐ on a PR card: open it in the browser. Chrome coming forward auto-engages
    /// free mode on it, so the pad keeps driving straight into the review.
    func openCurrentPR() {
        guard let pr = currentPR, let url = URL(string: pr.url) else { return }
        Diag.log("open PR: \(url.absoluteString)")
        NSWorkspace.shared.open(url)
    }

    /// Ⓐ on a session card: open that session in the Claude desktop app.
    ///
    /// `claude://resume?session=<uuid>` — a route built for exactly this. The app calls
    /// `importCliSession`, converting the CLI session into a desktop one, confirmed in
    /// its own log:
    ///
    ///     Resume deep link: importing CLI session ba0373a3-…
    ///     Imported CLI session ba0373a3-… as Desktop session local_ba0373a3-…
    ///
    /// Two wrong guesses preceded it, both worth recording. Copying the title to the
    /// clipboard and asking you to paste it into search was a hint standing in for an
    /// action — it landed in whichever session was already open. Then
    /// `claude://claude.ai/code/<id>` opened a blank window and hung the app: that
    /// prefix appears in the bundle, but it is a web path, not a deep-link route.
    ///
    /// The lesson is that the routes are enumerated in the asar as a proper table
    /// (`Resume="resume"`), so they can be read rather than guessed at from strings.
    func openCurrentSession() {
        guard let session = current else { return }
        guard let url = URL(string: "claude://resume?session=\(session.sessionId)") else { return }
        Diag.log("open: \(url.absoluteString)")
        NSWorkspace.shared.open(url)
        // No toast: the Claude window coming forward is its own confirmation, and a note
        // that names the session merely repeats what the screen now shows.
        // Free mode once the import has landed and drawn, so the pad carries on inside.
        Task {
            try? await Task.sleep(for: .milliseconds(1200))
            free.activate(bundleID: "com.anthropic.claudefordesktop")
        }
    }

    /// View (⧉). One button to leave and one to come back would be two things to
    /// remember; this is the same press either way, which is what makes it usable without
    /// looking at the pad.
    func toggleFreeMode() {
        if free.active {
            exitFreeMode()
            return
        }
        // Hide, rather than activate a remembered app. Hiding hands the foreground to
        // whatever macOS itself considers previous, which is both the right answer and
        // free of bookkeeping.
        //
        // The first version looked up a bundle id recorded when an app came forward, which
        // made the button useless in exactly the case it exists for: on a fresh launch
        // nothing had come forward yet, so the button meant to get you *into* free mode
        // had nowhere to go. Free mode then engages by itself, since it follows whatever is
        // frontmost.
        Diag.log("freemode: hiding to hand over the foreground")
        NSApp.hide(nil)
    }

    func exitFreeMode() {
        free.active = false
        NSApp.activate(ignoringOtherApps: true)
        if Self.handoff[section] != nil { section = .agents }
    }

    /// Spawns the Node sidecar and decodes its JSON. The sidecar owns the SDK
    /// because the Agent SDK is TS/Python only — Swift never touches auth.
    func load() async {
        guard let script = Bundle.main.url(forResource: "sessions", withExtension: "mjs")
                ?? Bundle.main.resourceURL?.appending(path: "sidecar/sessions.mjs") else {
            loadError = "sidecar not found in bundle"; return
        }
        do {
            let data = try await Self.run(script: script)
            sessions = try JSONDecoder().decode([Session].self, from: data)
            buildPreviews()
            regroup()
            loadError = sessions.isEmpty ? "no sessions found" : nil
        } catch {
            loadError = error.localizedDescription
        }
    }

    /// Fetches your open pull requests via the gh CLI and groups them by repo.
    ///
    /// `gh search prs` is one cross-repo call — it finds every open PR you authored
    /// without our having to know which repos to ask about. gh is run by absolute
    /// path (resolved once, below) rather than through a login shell, so its JSON
    /// reaches us unpolluted by any banner a `.zprofile` might print.
    func loadPRs() async {
        guard !prLoading else { return }
        prLoading = true
        defer { prLoading = false }
        do {
            let data = try await Self.runGH([
                "search", "prs", "--author=@me", "--state=open", "--limit", "100",
                "--json", "repository,number,title,url,updatedAt,isDraft",
            ])
            let prs = try JSONDecoder().decode([PullRequest].self, from: data)
            prGroups = Dictionary(grouping: prs, by: \.repo)
                .map { PRGroup(repo: $0.key, prs: $0.value.sorted { $0.updated > $1.updated }) }
                // Repo with the most recently touched PR first, matching how the
                // session shelves order by recency.
                .sorted { ($0.prs.first?.updated ?? .distantPast) > ($1.prs.first?.updated ?? .distantPast) }
            prGroupIndex = min(prGroupIndex, max(prGroups.count - 1, 0))
            prItemIndex = 0
            prError = prs.isEmpty ? "No open PRs" : nil
            Diag.log("github: \(prs.count) open PRs across \(prGroups.count) repos"
                     + (prGroups.isEmpty ? "" : " — " + prGroups.map { "\($0.repo)×\($0.prs.count)" }.joined(separator: " ")))
        } catch {
            prError = error.localizedDescription
            Diag.log("github: load failed — \(error.localizedDescription)")
        }
    }

    /// Resolves a tool's absolute path via the login shell, once.
    ///
    /// Apps launched by LaunchServices inherit a minimal PATH that excludes
    /// homebrew, Volta, nvm and asdf — so `/usr/bin/env node` fails even though it
    /// works in a terminal. Asking the login shell where the tool lives handles
    /// every version manager without hardcoding a path.
    static func loginShellPath(of tool: String) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", "command -v \(tool)"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        // A login shell may print banners; the path is the last non-empty line.
        let line = String(decoding: data, as: UTF8.self)
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .last { !$0.isEmpty }
        guard let line, FileManager.default.isExecutableFile(atPath: line) else { return nil }
        return line
    }

    static let nodePath: String? = loginShellPath(of: "node")
    static let ghPath: String? = loginShellPath(of: "gh")

    /// Runs gh directly by absolute path (no shell) and returns its stdout.
    private static func runGH(_ args: [String]) async throws -> Data {
        guard let gh = ghPath else {
            throw NSError(domain: "gh", code: 2, userInfo: [
                NSLocalizedDescriptionKey:
                    "GitHub CLI not found. Install it (brew install gh) and run gh auth login.",
            ])
        }
        return try await withCheckedThrowingContinuation { cont in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: gh)
            p.arguments = args
            let out = Pipe(), err = Pipe()
            p.standardOutput = out; p.standardError = err
            p.terminationHandler = { proc in
                let d = out.fileHandleForReading.readDataToEndOfFile()
                if proc.terminationStatus == 0 {
                    cont.resume(returning: d)
                } else {
                    let e = String(decoding: err.fileHandleForReading.readDataToEndOfFile(),
                                   as: UTF8.self)
                    cont.resume(throwing: NSError(domain: "gh", code: 1,
                        userInfo: [NSLocalizedDescriptionKey: e.isEmpty ? "gh failed" : e]))
                }
            }
            do { try p.run() } catch { cont.resume(throwing: error) }
        }
    }

    private static func run(script: URL, stdin: Data? = nil) async throws -> Data {
        guard let node = nodePath else {
            throw NSError(domain: "sidecar", code: 2, userInfo: [
                NSLocalizedDescriptionKey:
                    "Could not find node on your login shell PATH. Install Node 22+ and relaunch."
            ])
        }
        return try await withCheckedThrowingContinuation { cont in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: node)
            p.arguments = [script.path]
            p.currentDirectoryURL = script.deletingLastPathComponent()
            let out = Pipe(), err = Pipe()
            p.standardOutput = out; p.standardError = err
            let input = Pipe()
            if stdin != nil { p.standardInput = input }
            p.terminationHandler = { proc in
                let d = out.fileHandleForReading.readDataToEndOfFile()
                if proc.terminationStatus == 0, !d.isEmpty {
                    cont.resume(returning: d)
                } else {
                    let e = String(decoding: err.fileHandleForReading.readDataToEndOfFile(),
                                   as: UTF8.self)
                    cont.resume(throwing: NSError(domain: "sidecar", code: 1,
                        userInfo: [NSLocalizedDescriptionKey: e.isEmpty ? "sidecar failed" : e]))
                }
            }
            do {
                try p.run()
                // After run, or the child has no reader yet and a large payload blocks.
                if let stdin {
                    input.fileHandleForWriting.write(stdin)
                    try? input.fileHandleForWriting.close()
                }
            } catch { cont.resume(throwing: error) }
        }
    }
}
