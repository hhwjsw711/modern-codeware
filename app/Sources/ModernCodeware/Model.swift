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
    case agents, chat, slack, github, linear
    var id: String { rawValue }
    var label: String {
        switch self {
        case .agents: "Agents"; case .chat: "Chat"; case .slack: "Slack"
        case .github: "GitHub"; case .linear: "Linear"
        }
    }
    /// SF Symbol shown until a real brand mark is dropped into `icons/`.
    /// Apple ships console logos (`logo.xbox`) but not third-party trademarks,
    /// so GitHub / Slack / Chrome / Claude need supplied assets.
    var symbol: String {
        switch self {
        case .agents: "sparkles"
        case .chat: "text.bubble"
        case .slack: "bubble.left.and.bubble.right"
        case .github: "arrow.triangle.branch"
        case .linear: "list.bullet.rectangle"
        }
    }

    /// Filename in `icons/` (PDF preferred — vector and template-tintable).
    /// nil means this section is meant to use the system symbol permanently.
    var brandAsset: String? {
        switch self {
        case .agents: "claude.svg"
        case .chat: nil
        // Extracted from the locally installed Slack.app rather than a mirror —
        // Slack had their mark pulled from Simple Icons, so this comes from
        // software already licensed on this machine. See icons/README.md.
        case .slack: "slack.png"
        case .github: "github.svg"
        case .linear: "linear.svg"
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
    /// Ramp progress 0…1, its heading, and what the gesture has covered so far.
    private var ramp: Double = 0
    private var rampHeading: CGPoint = .zero
    private var cursorTravel: CGFloat = 0
    private var cursorGestureStart = Date()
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
    let chat = ChatClient()
    /// The agent's hands. Constructed eagerly but not *listening* until the first spoken task
    /// calls `start()` — see `dispatchAgent`. `@ObservationIgnored` because `lazy` and the
    /// `@Observable` macro cannot coexist, and nothing observes this anyway.
    @ObservationIgnored lazy var uiControl = UIControlServer(free: free)
    /// Linear's own selection, for the same reason GitHub and Slack keep theirs.
    /// Session armed for deletion by a first Ⓧ. A second Ⓧ on the same session deletes it.
    ///
    /// Two presses because this is the one irreversible thing in the app — the transcript is
    /// removed from disk, not archived. One press would put permanent data loss a thumb-twitch
    /// away on a device with no undo and no keyboard.
    var armedForDelete: String?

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

    /// Share held, and whether a media sub-action fired during this hold — so a bare tap can be
    /// told from a hold-and-do-something and mapped to play/pause.
    private var mediaMode = false
    private var mediaActedDuringHold = false
    /// Menu (☰) held — the window-and-app control modifier.
    private var menuHeld = false
    /// LB held — the app-specific modifier. `appActedDuringHold` is what preserves the tap: a
    /// press-and-release with nothing in between still steps a section, exactly as LB always did.
    private(set) var appHeld = false
    private var appActedDuringHold = false
    /// A one-line result, shown briefly on the app-actions card. Exists because a spatial action
    /// that finds nothing must SAY so — a chord that silently does nothing is indistinguishable
    /// from a mis-press, which is the failure mode that wasted most of today.
    private(set) var appFlash = ""
    /// An app's own keyboard surface is open and owns the pad.
    ///
    /// While this is true the D-pad sends real arrow keys, Ⓐ sends Return and Ⓑ sends Escape — so a
    /// jump-to is driven end to end from the controller: open it, arrow to the channel, commit. The
    /// ring hides too, because it would be pointing at something behind the palette that Ⓐ is not
    /// going to hit, which is exactly the confusion this fixes.
    private(set) var paletteOpen = false

    /// Rewrite this dictation into Noah's voice on release. Ⓐ toggles it WHILE RT is held.
    ///
    /// Off at the start of every dictation, always. A style filter that persisted would eventually
    /// rewrite something that should have gone out verbatim — a name, a command, a quote — and the
    /// failure would be invisible because the output still reads fine. Opting in per utterance means
    /// the default is your own words.
    private(set) var styleArmed = false
    private(set) var restyling = false
    private(set) var styleFailed = false
    /// The card appears only if the modifier is held a beat, so using a chord you already know
    /// never flashes a legend at you. Discoverability for the hesitant, invisible to the fluent.
    private(set) var appCardVisible = false
    private var appCardTimer: Timer?

    let settings = AgentSettings()
    let speech = Speech()
    let dictations = Dictations()

    /// The Ⓨ radial. Opened by HOLDING Ⓨ, in free mode and on our own screens alike. It was
    /// on-our-screens-only at first, on the reasoning that free-mode Ⓨ pastes and stealing a
    /// frequent action for a rare one is a bad trade — which was true, and made the radial
    /// unreachable in practice, because free mode is where this app is used. The tap/hold split
    /// keeps paste and costs it nothing.
    private(set) var radialOpen = false
    private(set) var radialIndex = 0

    /// One sector. `value` is what it currently reads, so the wheel shows STATE rather than a menu
    /// of verbs — you can see what the model is without changing it.
    struct RadialSector {
        let label: String
        let value: String
        let symbol: String
    }

    var radialSectors: [RadialSector] {
        [
            .init(label: "Model", value: settings.model, symbol: "cpu"),
            .init(label: "Effort", value: settings.effort, symbol: "brain"),
            .init(label: "Speak", value: settings.speak ? "on" : "off",
                  symbol: settings.speak ? "speaker.wave.2.fill" : "speaker.slash"),
            .init(label: "Speed", value: Self.rateLabel(settings.speed),
                  symbol: settings.speed > 1 ? "forward.fill" : "forward"),
            .init(label: "Offensive", value: settings.swear ? "on" : "off",
                  symbol: settings.swear ? "flame.fill" : "flame"),
            .init(label: "New session", value: "start fresh", symbol: "plus.bubble"),
        ]
    }

    /// "1×", "1.5×" — no trailing zero on the whole numbers, because "1.0×" next to "1.5×" reads as
    /// a precision the setting does not have.
    private static func rateLabel(_ speed: Double) -> String {
        let text = speed == speed.rounded() ? String(Int(speed)) : String(format: "%.2f", speed)
        return text.replacingOccurrences(of: "0$", with: "", options: .regularExpression) + "×"
    }

    func openRadial() {
        radialOpen = true
        radialIndex = 0
        Diag.log("radial: opened")
    }

    func closeRadial() {
        guard radialOpen else { return }
        radialOpen = false
        Diag.log("radial: closed")
    }

    /// Move the selection one sector round the dial, wrapping.
    ///
    /// This replaced direct cardinal selection when the fifth sector arrived. Pointing was the
    /// better interaction and it only works at exactly four: a D-pad has four directions, and on a
    /// five-sector dial some direction has to either do nothing or mean something arbitrary. The
    /// wheel still moves the short way round on screen, so it reads as a dial being turned.
    func radialStep(_ delta: Int) {
        let n = radialSectors.count
        guard n > 0 else { return }
        radialIndex = (radialIndex + delta + n) % n
    }

    /// Ⓐ on a sector. Cycles in place and LEAVES THE WHEEL OPEN, because the whole point of
    /// cycling is that you may want two steps — going to opus is often "press twice".
    /// "New session" is the exception: it is an action, not a setting, so it closes.
    func commitRadial() {
        switch radialIndex {
        case 0: settings.cycleModel()
        case 1: settings.cycleEffort()
        case 2:
            settings.toggleSpeak()
            if !settings.speak { speech.stop() }
        case 3:
            settings.cycleSpeed()
            speech.rate = Float(settings.speed)
        case 4: settings.toggleSwear()
        default:
            agentRun.startNewSession()
            section = .chat
            Task { await chat.load(sessionId: nil) }
            closeRadial()
        }
    }

    /// ☰ + RT magnification. Lives here rather than in FreeMode because it is not about the
    /// accessibility tree at all — it changes how the screen is presented, not what is on it.
    let zoom = Zoom()

    func trigger(_ kind: PadTrigger, pressure: Float, engaged: Bool) {
        triggerPressure = pressure
        // ☰ + RT magnifies instead of dictating. Ahead of the switch because it has to claim RT
        // outright: starting a dictation nobody asked for while you are leaning in to read
        // something would be worse than the zoom simply not working. Keeping the claim while
        // `zoom.active` is what makes releasing the trigger PARK the magnification rather than fall
        // through and end a dictation that never began.
        if kind == .dictate, menuHeld || zoom.active {
            zoom.drive(pressure: pressure)
            return
        }
        switch (kind, engaged) {
        case (.talk, true):
            if voiceMode != .command {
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
            if voiceMode != .dictate {
                // Every dictation starts unstyled. See styleArmed.
                styleArmed = false
                styleFailed = false
                voiceMode = .dictate
                voice?.beginDictation()
            }
        case (.dictate, false):
            if voiceMode == .dictate { voiceMode = .idle; voice?.endDictation() }
        }
    }

    /// Run one app-specific action.
    ///
    /// A keystroke is trusted outright — the app either understands it or it does not, and either
    /// way nothing here can tell. A spatial hit is different: it CAN fail, and it must say so out
    /// loud rather than leave the press looking like it did nothing.
    private func appAction(_ action: AppAction) {
        switch action {
        case .key(let code, let mods, let label, let palette):
            free.sendRawKey(code, flags: mods)
            appFlash = label
            if palette {
                paletteOpen = true
                Diag.log("app-action: \(label) → key in \(free.appName); palette owns the pad")
            } else {
                Diag.log("app-action: \(label) → key in \(free.appName)")
            }
        case .nearest(let roles, let contains, let label, let modifiers):
            if free.clickNearestCursor(roles: roles, contains: contains, modifiers: modifiers) {
                appFlash = label
                Diag.log("app-action: \(label) → hit in \(free.appName)")
            } else {
                appFlash = "no match for \(label)"
                let roleList = roles.sorted().joined(separator: "/")
                Diag.log("app-action: \(label) FOUND NOTHING in \(free.appName) "
                         + "— roles \(roleList), contains \(contains ?? "any")")
            }
        }
    }

    /// What an UNCLAIMED intent does on our own screens.
    ///
    /// Lives here rather than in the view so the pad test and the real handler run the same code.
    /// They used to be two copies of the same switch, and the copy in MCW_PAD_TEST covered only the
    /// D-pad and bumpers — so a synthetic Ⓨ silently did nothing and the radial looked broken when
    /// it was fine. A harness that does not match the thing it tests is worse than no harness.
    func padFallback(_ intent: PadIntent) {
        switch intent {
        case .left:  moveItem(-1)
        case .right: moveItem(1)
        case .up:    moveGroup(-1)
        case .down:  moveGroup(1)
        case .sectionPrev: cycleSection(-1)
        case .sectionNext: cycleSection(1)
        // No transcript to confirm — padIntent already claimed Ⓐ if there were one — so on a
        // shelf it means "open what's focused": a session in Claude, or a PR in the browser.
        case .select: openSelection()
        // Held Ⓨ opens the radial here exactly as it does in free mode. A TAP does nothing on our
        // own screens — there is no text field to paste into — and leaving it dead is deliberate:
        // making the tap open the wheel here and paste over there is precisely the split that made
        // Ⓨ feel broken in the first place.
        case .radial: openRadial()
        case .freeMode: toggleFreeMode()
        case .remove: deleteFocused()
        case .back: dismissTranscript()
        // Region capture only means something over another app, where the cursor lives.
        default: break
        }
    }

    /// Wire speech to the run. Called once at startup.
    func wireSpeech() {
        // The rate is persisted, so it has to be carried across at launch — otherwise the dial
        // reads 1.5× from a previous session while the player runs at 1×.
        speech.rate = Float(settings.speed)
        agentRun.onProse = { [weak self] text in
            guard let self, self.settings.speak else { return }
            self.speech.feed(text)
        }
        agentRun.onEnded = { [weak self] cancelled in
            guard let self else { return }
            // Speak the trailing fragment, which had no exit hook before this one existed — an
            // answer whose last sentence lacked a full stop simply never got said. Not on a cancel:
            // Ⓧ means stop, and one more sentence arriving afterwards is the opposite of stopping.
            if !cancelled, self.settings.speak { self.speech.flush() }
            self.runEnded(cancelled: cancelled)
        }
    }

    private func closePalette(_ why: String) {
        guard paletteOpen else { return }
        paletteOpen = false
        Diag.log("app-action: palette \(why)")
    }

    /// Rewrite the settled dictation, in place, into Noah's voice.
    ///
    /// On failure the ORIGINAL stands and the card says the rewrite failed. Discarding what someone
    /// just dictated because a model call timed out would be indefensible; silently leaving the
    /// original while the card still promises a rewrite would be worse.
    /// Test seam for MCW_STYLE_TEST. Arming is a controller gesture that cannot be synthesised.
    func armStyleForTest() { styleArmed = true }

    private func restyle(_ text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        restyling = true
        styleFailed = false
        Task {
            do {
                let styled = try await Self.callRestyle(text)
                voice?.liveText = styled
                Diag.log("style: rewrote \(text.count) → \(styled.count) chars")
            } catch {
                styleFailed = true
                Diag.log("style: FAILED — \(error.localizedDescription); original kept")
            }
            restyling = false
        }
    }

    private static func callRestyle(_ text: String) async throws -> String {
        guard let script = Bundle.main.resourceURL?.appending(path: "sidecar/restyle.mjs") else {
            throw NSError(domain: "style", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "restyle sidecar missing"])
        }
        guard let claude = AgentRun.claudePath else {
            throw NSError(domain: "style", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "claude CLI not found"])
        }
        let stdin = try JSONSerialization.data(
            withJSONObject: ["text": text, "claudePath": claude])
        let data = try await run(script: script, stdin: stdin)
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let out = (obj["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !out.isEmpty else {
            throw NSError(domain: "style", code: 4,
                          userInfo: [NSLocalizedDescriptionKey: "empty rewrite"])
        }
        return out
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
        // Recorded HERE, at confirm, not when the words were transcribed. Ⓐ is the moment a
        // dictation stops being a guess at what you said and becomes text you kept — everything
        // before it is drafts and misheard fragments, which is not a history worth scrolling.
        dictations.record(text)
        insert(text)
        voice?.liveText = ""
        resetReadingScroll()
    }

    /// Put text on the clipboard, and into the app in front if there is one.
    ///
    /// Split out of `confirmTranscript` so replaying a row from the history is the SAME action as
    /// confirming it the first time, rather than a second implementation that drifts. The paste
    /// goes to keyboard focus and is attempted without predicting whether the target can accept
    /// it — see the note above; the copy cannot fail, so trying is pure upside.
    func insert(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        if free.active { free.pasteClipboard() }
    }

    /// Ⓑ.
    func dismissTranscript() {
        voice?.liveText = ""
        resetReadingScroll()
    }

    /// Routed while free mode is active: the pad drives the other app, not our
    /// shelves. Exiting is the one thing that must always work, so ☰ is handled
    /// before anything else.
    /// How stick deflection becomes pointer speed.
    ///
    /// TWO SEPARATE MECHANISMS, which is the standard shape for this and worth naming because
    /// they are easy to confuse for one knob. The CURVE maps how far the stick is pushed to how
    /// fast the pointer moves; squaring it is what keeps small pushes fine, so nearby things stay
    /// selectable. The RAMP multiplies that speed the longer the stick is held one way, which is
    /// what makes crossing a 4K desktop quick. Games ship both, and these are their names:
    /// Fortnite exposes Look Input Curve alongside Boost and Boost Ramp Time, and Call of Duty
    /// and Apex call the second one aim acceleration.
    ///
    /// One curve cannot do both jobs, which is the reason for the split rather than a steeper
    /// exponent. Steep enough to cross 3840px in under a second makes the stick's upper travel
    /// useless for pointing; gentle enough to point well makes crossing the screen a two-second
    /// push. Separating "how hard am I pushing" from "how long have I been pushing" is what lets
    /// one stick do fine work and long travel.
    private enum Pointer {
        static let deadzone: Float = 0.16
        /// Pixels per frame at full deflection, before any boost. This is the number you feel
        /// off the line, and it was set too high — 22 crossed a third of the screen in the first
        /// half second, so the ramp had nothing left to add and the whole thing read as fast
        /// rather than accelerating.
        static let speed: CGFloat = 15
        /// Multiplier once the ramp is full. Raised as the floor came down, so the top end is
        /// unchanged: 15 * 5.2 is within a pixel per frame of the old 22 * 3.6. Only the approach
        /// to it is slower, which is the whole point — the fast end was never the complaint.
        static let boost: CGFloat = 5.2
        /// Seconds of sustained deflection to get there.
        static let rampTime: Double = 0.75
    }

    func rightStick(_ x: Float, _ y: Float) {
        rightX = x
        rightY = y
        let live = abs(x) > Pointer.deadzone || abs(y) > Pointer.deadzone
        guard live else { endCursorGesture(); return }
        // No free-mode gate: the right stick moves the pointer over any app, ours included,
        // so pointing works the same whether or not free mode is engaged.
        guard cursorDriver == nil else { return }
        ramp = 0
        rampHeading = .zero
        cursorTravel = 0
        cursorGestureStart = Date()
        cursorDriver = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let dx = self.rightX, dy = self.rightY
                guard abs(dx) > Pointer.deadzone || abs(dy) > Pointer.deadzone else {
                    self.endCursorGesture(); return
                }
                // Reversing starts the ramp over. The ramp exists to reward a sustained push one
                // way, and carrying accumulated speed through a direction change is exactly how a
                // pointer overshoots what you turned back toward.
                let heading = CGPoint(x: CGFloat(dx), y: CGFloat(dy))
                let sameWay = self.rampHeading == .zero
                    || self.rampHeading.x * heading.x + self.rampHeading.y * heading.y > 0
                self.ramp = sameWay ? min(self.ramp + (1.0 / 60) / Pointer.rampTime, 1) : 0
                self.rampHeading = heading
                // Squared rather than linear so the onset is gentle: a deliberate short push
                // finishes before the boost is worth anything, which is what protects the
                // precision the curve is there to provide.
                let boost = 1 + (Pointer.boost - 1) * CGFloat(self.ramp * self.ramp)
                let vx = CGFloat(dx * abs(dx)) * Pointer.speed * boost
                // Stick up is +1; screen y grows downward.
                let vy = CGFloat(-dy * abs(dy)) * Pointer.speed * boost
                self.cursorTravel += (vx * vx + vy * vy).squareRoot()
                self.free.moveCursor(dx: vx, dy: vy)
            }
        }
    }

    /// Stop driving, and say what the gesture did. The summary is the only way the ramp is
    /// observable from outside — every frame of it would flood the log, and a peak multiplier with
    /// a distance is what the numbers actually need to be judged on.
    private func endCursorGesture() {
        guard cursorDriver != nil else { return }
        cursorDriver?.invalidate()
        cursorDriver = nil
        let held = Date().timeIntervalSince(cursorGestureStart)
        let peak = 1 + (Pointer.boost - 1) * CGFloat(ramp * ramp)
        Diag.log(String(format: "cursor: %.2fs held, ramp %.2f, peak %.1fx, travelled %.0fpx",
                        held, ramp, peak, cursorTravel))
        ramp = 0
        rampHeading = .zero
    }

    func padIntent(_ intent: PadIntent) -> Bool {
        // Share-held media control, checked FIRST and so ahead of every other owner. Pausing what
        // is playing has to work over any app, any section, even mid-agent-run — the whole point of
        // a media key is that it does not care what is in front — so nothing below gets to claim
        // the button before this does. When Share is not held every case here is inert, so this
        // costs the rest of the routing nothing.
        switch intent {
        case .mediaModDown:
            mediaMode = true
            mediaActedDuringHold = false
            return true
        case .mediaModUp:
            // A BARE TAP IS PLAY/PAUSE IN FREE MODE, next section at home.
            //
            // Context decides, and here that is honest rather than clever: in free mode you are
            // driving something else — usually watching or listening — so a tap on the media
            // button should do the thing every remote does. At home you are moving between our own
            // sections and there is nothing playing to pause.
            //
            // I had this on RB+Ⓐ to protect the tap for navigation, and that was wrong: reaching
            // for a media button and getting an app switcher is exactly the surprise the control
            // map is supposed to prevent. The switcher moves to LB's tap, which did nothing in free
            // mode, so it costs nothing.
            let wasTap = mediaMode && !mediaActedDuringHold
            mediaMode = false
            if wasTap {
                if free.active {
                    MediaKey.post(MediaKey.playPause)
                    Diag.log("media: play/pause")
                } else {
                    cycleSection(1)
                }
            }
            return true
        case .appModDown:
            appHeld = true
            appActedDuringHold = false
            appFlash = ""
            appCardTimer?.invalidate()
            appCardTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { _ in
                MainActor.assumeIsolated { self.appCardVisible = true }
            }
            return true
        case .appModUp:
            appHeld = false
            appCardTimer?.invalidate()
            appCardTimer = nil
            appCardVisible = false
            // A bare tap: previous section at home, and the app switcher in free mode — the job
            // it used to have, taken back now that RB's tap is play/pause.
            if !appActedDuringHold {
                if free.active { free.cycleApp(1) } else { cycleSection(-1) }
            }
            appActedDuringHold = false
            return true
        case .menuModDown:
            menuHeld = true
            return true
        case .menuModUp:
            menuHeld = false
            // Releasing the modifier is what ends the magnification — that is the ephemerality:
            // there is no zoomed state to get stranded in, because the thing holding it open is a
            // button under your thumb.
            zoom.reset()
            return true
        default:
            break
        }
        // The history owns the pad while it is up, same as the radial and for the same reason: it
        // is a modal list on screen, and anything acting underneath it would be invisible. Ahead of
        // the radial only because the two can never both be open.
        if dictations.open {
            switch intent {
            case .up:   dictations.move(-1); return true
            case .down: dictations.move(1);  return true
            // Ⓐ puts it back — clipboard, and into the app in front if there is one. Exactly what
            // Ⓐ did when the words were first dictated, through the same call, so an old row
            // behaves the way the row's own history taught you it would.
            case .select:
                let text = dictations.selected?.text
                dictations.close()
                if let text {
                    Diag.log("dictations: inserting \"\(text.prefix(60))\"")
                    insert(text)
                }
                return true
            case .paste:  dictations.toggleFavourite(); return true
            case .remove: dictations.toggleView(); return true
            case .back:   dictations.close(); return true
            // Everything else is swallowed rather than falling through, so a stray bumper does not
            // switch apps underneath a list you are reading.
            default: return true
            }
        }
        // The radial owns the pad while it is up — it is a modal choice on screen, and anything
        // else acting underneath it would be invisible.
        if radialOpen {
            switch intent {
            // THE D-PAD POINTS AT SECTORS while there are four of them: up selects the one at the
            // top, no stepping and no wondering which way the cursor went. Past four it CANNOT,
            // and the honest thing is to say so rather than fake it — a D-pad has four directions,
            // a five-sector dial has five, and mapping "up" to whichever sector is nearest the top
            // would mean one direction quietly doing nothing on some dials and something on others.
            //
            // So the fifth sector cost the pointing. Over four, left/up step back and right/down
            // step forward, which is what the wheel did originally.
            case .up:    radialStep(-1); return true
            case .left:  radialStep(-1); return true
            case .right: radialStep(1);  return true
            case .down:  radialStep(1);  return true
            case .select: commitRadial(); return true
            // Ⓑ closes, and so does holding Ⓨ again — the gesture that opened it. A tap of Ⓨ is
            // swallowed rather than closing, because the tap and the hold are one button and
            // dismissing on the wrong half of that is the failure this split exists to avoid.
            case .back, .radial: closeRadial(); return true
            default: return true
            }
        }
        // While RT is held, Ⓐ arms the rewrite for THIS utterance. Claimed before anything else
        // because Ⓐ otherwise clicks the pointer, and clicking mid-sentence is both useless and
        // destructive. The toggle is deliberately reachable during the hold rather than after: you
        // decide as you speak, and by the time the transcript settles the decision is already made.
        if voiceMode == .dictate, intent == .select {
            styleArmed.toggle()
            Diag.log("style: \(styleArmed ? "armed" : "off") for this dictation")
            return true
        }
        // A palette the pad opened owns the pad until it is answered. Ahead of the app-action block
        // so Ⓐ commits the palette rather than re-running the chord that opened it.
        if paletteOpen, free.active, !appHeld {
            switch intent {
            // Arrows are already what the D-pad sends in free mode, so they need no special case —
            // Slack's switcher walks itself. Only the COMMIT differs, and only here.
            //
            // Ⓐ as Return is safe in a palette and nowhere else, which is the whole reason this
            // mode is declared rather than assumed: Return in a composer is Send, and the LT+Ⓨ
            // binding exists precisely so that "message a colleague" is never one bare press away.
            // Inside a jump-to, Return selects a channel and cannot send anything to anyone.
            case .select:
                free.sendReturn(); closePalette("committed"); return true
            case .back:
                free.escape(); closePalette("cancelled"); return true
            default: break
            }
        }
        // LB + button: whatever that means in the app in front. Ahead of every other claim because
        // the whole point is that these beat the generic bindings while the modifier is down.
        if appHeld, free.active {
            if let action = AppActions.actions(for: free.frontmostBundleID)[intent] {
                appActedDuringHold = true
                appAction(action)
                return true
            }
            // An unmapped button under the modifier is consumed rather than falling through: LB+Ⓑ
            // should not quietly do the generic Ⓑ thing, because that is how a chord you
            // misremembered turns into an action you did not want.
            if [.select, .paste, .remove, .back, .up, .down, .left, .right].contains(intent) {
                appActedDuringHold = true
                appFlash = "nothing bound"
                return true
            }
        }
        // ☰ + button, and it sits HERE — above the ambient handlers — for exactly the reason
        // the LB block above does: a held modifier is supposed to beat the generic bindings.
        // Below them it did not. ☰ + Ⓑ was swallowed by the agent card's plain Ⓑ whenever a run
        // was on screen, so the history simply would not open, and every other ☰ chord had the
        // same latent shadowing waiting for the right thing to be up at the time.
        if menuHeld {
            switch intent {
            case .left:  free.tileFocusedWindow(.left);  return true
            case .right: free.tileFocusedWindow(.right); return true
            case .up:    free.tileFocusedWindow(.full);  return true
            // ↓ hides the frontmost app — ⌘H. The set is ← left half, → right half, ↑ fill,
            // ↓ get it out of the way.
            case .down:  free.hideFrontmostApp(); return true
            // Ⓧ quits the frontmost app — ⌘Q. Ⓧ is close/delete everywhere else, so under the
            // modifier it is "close the whole app". This replaced the old clear-field macro, which
            // shared this chord and had to give way.
            case .remove: free.quitFrontmostApp(); return true
            // Menu + Ⓐ opens the target in a new tab; Menu + Ⓨ sends Return (Send, in a composer)
            // — both only meaningful over an app free mode is driving.
            case .select:
                if free.active { free.pressNewTab(); return true }
            case .paste:
                if free.active { free.sendReturn(); return true }
            // ☰ + Ⓑ opens what you have said before. The last free slot under this modifier, and
            // the only one that works the same in free mode and at home — unlike its neighbours,
            // which all act on the app in front. The history is about YOU, not about the window.
            case .back:
                dictations.show()
                return true
            default: break
            }
        }

        if mediaMode {
            // ↑↓ is volume and ←→ is track — the vertical-is-level, horizontal-is-timeline mapping
            // a steering wheel and most remotes already use, so it needs no learning. The D-pad
            // repeat gives held-to-keep-raising on volume for free; it also means holding ←/→ skips
            // repeatedly, which is a fair reading of "hold to skip more".
            switch intent {
            case .up:    MediaKey.post(MediaKey.soundUp);   Diag.log("media: volume up");   mediaActedDuringHold = true; return true
            case .down:  MediaKey.post(MediaKey.soundDown); Diag.log("media: volume down"); mediaActedDuringHold = true; return true
            case .left:  MediaKey.post(MediaKey.previous);  Diag.log("media: previous");    mediaActedDuringHold = true; return true
            case .right: MediaKey.post(MediaKey.next);      Diag.log("media: next");        mediaActedDuringHold = true; return true
            case .paste: MediaKey.post(MediaKey.mute);      Diag.log("media: mute");        mediaActedDuringHold = true; return true
            // RB+Ⓐ is play/pause too, so the chord still works for anyone who learned it and so
            // it is reachable at home where a bare tap changes section.
            case .select: MediaKey.post(MediaKey.playPause); Diag.log("media: play/pause"); mediaActedDuringHold = true; return true
            // Share does not trap the other buttons: anything that is not a media sub-action falls
            // through to its normal job, so you are never stuck in "media mode".
            default: break
            }
        }
        // A settled transcript owns the face buttons wherever it appears — the same
        // rule a decision card follows. Without this, free mode swallowed Ⓐ/Ⓑ and
        // sent them to the AX target instead, so the Copy/Clear captions on screen
        // were describing something that could not happen.
        //
        // A live or finished agent run owns Ⓑ before anything else does: it is the frontmost
        // thing on screen, and the caption says "dismiss". This block was deleted by accident
        // in a6dd70a — the cut for the dead plan path ran one hunk too far and took it with
        // it — which is why Ⓑ stopped closing the card.
        // Ⓑ ONLY. The card is an overlay, not a modal: an agent run takes tens of seconds and
        // there is no reason to freeze the pad while it works. Claiming every intent here meant
        // the bumpers could not change section, the D-pad could not move, and the whole console
        // went dead until the run finished — so this claims the one button it owns and lets
        // everything else through.
        // Ⓑ stops speech first. It is the loudest thing in the room, so silencing it should not
        // also dismiss the card you were listening to — that takes a second press.
        if intent == .back, speech.isSpeaking {
            speech.stop()
            return true
        }
        if agentRun.running || agentRun.finished, intent == .back {
            // Cancel AND clear. Cancelling alone left a "Stopped" card sitting there, so
            // the press appeared to do nothing when it had in fact killed the run.
            if agentRun.running { agentRun.cancel() }
            agentRun.dismiss()
            return true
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
            // Up/down move a whole row, keeping the column — the switcher wraps onto rows now,
            // so without this the lower rows were reachable only by pressing right many times.
            case .up:   free.cycleRow(-1)
            case .down: free.cycleRow(1)
            // Ⓨ favourites the highlighted app. Only meaningful while the switcher is up, and
            // this block already owns every intent for that duration, so it does not collide
            // with Ⓨ-as-paste out in an app.
            case .paste: free.toggleFavourite()
            // Ⓧ widens the list to everything installed, so an app that is not open yet is still
            // reachable without leaving the switcher.
            case .remove: free.toggleShowAll()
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
        // The manual cursor owns the face buttons wherever it is active, ours app included:
        // Ⓐ clicks at the pointer, and the D-pad returns to normal navigation (falling
        // through, so on our own shelves it still moves focus). Runs before the free-mode
        // guard so it is not limited to other apps.
        if free.cursorMode {
            switch intent {
            case .select:    free.beginDrag(); return true
            case .selectEnd: free.endDrag();   return true
            case .left, .right, .up, .down: free.exitCursorMode()   // then fall through to nav
            default: break
            }
        }
        guard free.active else { return false }
        // In a text field the D-pad moves the caret instead of the ring. Ⓑ and the right-stick
        // cursor are both still exits, so this is a mode you can leave.
        switch intent {
        // THE D-PAD IS THE ARROW KEYS, not a mover for our own ring.
        //
        // Apps are built for arrows: ↑↓ walks Slack's messages in the order Slack intends, with
        // Slack's own focus visible in Slack's own idiom. Our spatial ring only ever approximated
        // that, and it inherited every weakness of the accessibility tree — Chrome, Messages and
        // Finder all truncate past 900 targets, a Chrome walk costs ~900ms with two displays, and
        // Slack's composer does not advertise itself as pressable at all. Arrow keys have none of
        // those failure modes.
        //
        // What the ring was for is covered better from both sides: the right-stick cursor reaches
        // ANYTHING by position with no tree involved, and the LB chords handle the per-app jumps
        // that would otherwise need navigating to (Slack's jump-to is ⌘K, not a journey). The tree
        // itself stays — the AGENT needs it for /targets and click-by-index — it is just no longer
        // what the human's D-pad drives.
        //
        // This also subsumes the old text-field special case, which sent these same four keycodes:
        // in a field an arrow moves the caret because that is what an arrow does there. One binding,
        // no mode to be in or get out of.
        case .left:  free.sendArrow(.left)
        case .right: free.sendArrow(.right)
        case .up:    free.sendArrow(.up)
        case .down:  free.sendArrow(.down)
        // Ⓐ clicks the POINTER, always. It used to press the ring's target when the cursor was
        // idle, and that stopped making sense when the D-pad became the arrow keys: nothing moves
        // the ring any more, so pressing it meant activating whatever the tree happened to adopt —
        // invisible to the person holding the pad. The pointer is the one aiming device left, and it
        // is on screen where you can see it.
        case .select: free.clickCursor()
        // Ⓐ released with no drag under way. Only the cursor holds the button down, and that case
        // is claimed above — pressing the ring's target is one action, not a press and a release.
        case .selectEnd: break
        case .back:  free.back()
        case .paste: free.pasteClipboard()
        case .radial: openRadial()
        case .freeMode: exitFreeMode()
        // Ⓧ is "delete" here too — the object is the character before the caret rather than a
        // session. Deleting someone else's DM or PR is still not a thing, but a backspace in a
        // field you are dictating into is exactly what Ⓧ should do.
        case .remove: free.sendBackspace()
        case .markCorner: free.markCaptureCorner()
        case .rightClick: free.pressStick()
        // In free mode the bumpers switch apps rather than our sections — the ring
        // follows whatever comes forward, so this is ⌘-Tab for the couch.
        case .sectionPrev: free.cycleApp(-1)
        case .sectionNext: free.cycleApp(1)
        // Handled at the top of padIntent, before this block is ever reached — listed only so the
        // switch stays exhaustive and a future modifier intent cannot be silently dropped here.
        case .mediaModDown, .mediaModUp, .menuModDown, .menuModUp,
             .appModDown, .appModUp: break
        }
        return true
    }

    // MARK: Agent plans

    /// What the agent is doing or waiting on, shown in free mode. A plan you cannot
    /// read is a plan you cannot meaningfully confirm.
    /// A spoken task, dispatched. On Agents with a focused session it becomes a live
    /// agentic run in that session's repo; elsewhere it stays the read-only answer path,
    /// which cannot edit anything.
    /// LT talks to one continuous agent, wherever you are. Once a run has reported a session
    /// it resumes that, in the directory it ran in, so every command is the next turn of the
    /// same chat. The first command has no thread yet, so it opens one in the focused
    /// session's repo — or the most recent one — which is a real git repo the agent can work
    /// in, never a bare home directory.
    /// A follow-up spoken while a run was still going, waiting for its turn.
    ///
    /// ONE SLOT, not a queue, despite the name this got called by. Three parked instructions you
    /// cannot see properly is worse than one you can: speaking again replaces what is waiting, which
    /// is also what you mean nine times out of ten — the second thought supersedes the first.
    private(set) var queuedPrompt: String?

    /// Park a follow-up rather than dropping it.
    ///
    /// `AgentRun.start` refuses while a run is going, and until now that refusal was the end of the
    /// story: the sentence was gone. So mid-run you had two options, wait or Ⓧ, and one run in ten
    /// ended up cancelled — almost always "I have new information and no way to give it to you".
    ///
    /// IT WAITS, it does not interrupt. Cutting off a turn mid-tool-call throws away work the agent
    /// has already done and leaves the repo in whatever half-state the kill landed on. Waiting costs
    /// only the tail of the current turn, and the follow-up then arrives as the next thing you said
    /// in the same conversation — which is exactly what it is.
    private func queueFollowUp(_ text: String) {
        let replacing = queuedPrompt != nil
        queuedPrompt = text
        Diag.log("agent: queued for after this run\(replacing ? " (replacing the last)" : "") "
                 + "— \"\(text.prefix(60))\"")
    }

    /// Called when a run ends. Sends the parked follow-up, unless the run was killed.
    func runEnded(cancelled: Bool) {
        guard let next = queuedPrompt else { return }
        queuedPrompt = nil
        // Ⓧ means abandon this line of work, and the follow-up belongs to it — firing it into a
        // thread you just gave up on would be the opposite of what the press asked for. No separate
        // binding to clear the slot, because this is the one moment you would want one.
        guard !cancelled else {
            Diag.log("agent: dropped the queued follow-up, the run was cancelled")
            return
        }
        Diag.log("agent: sending the queued follow-up — \"\(next.prefix(60))\"")
        dispatchAgent(next)
    }

    private func dispatchAgent(_ text: String) {
        // The whole point. Anything spoken mid-run waits instead of vanishing.
        if agentRun.running {
            queueFollowUp(text)
            return
        }
        let cwd = agentRun.lastCwd
            ?? current?.cwd
            ?? groups.first?.sessions.first?.cwd
            ?? NSHomeDirectory()
        // Idempotent, and normally already running from launch. Kept here as a backstop for
        // the case where startup ordering changes — a run that silently loses its hands is
        // hard to spot, because the agent will just reach for osascript instead.
        uiControl.start()
        // Whether to hold committing actions is read from the words, in code — not left to
        // the model, for the same reason navMatch is not. "Wait till I confirm" has to mean it
        // even when the model would rather be helpful.
        uiControl.holdCommits = Self.asksForConfirmation(text)
        // The answer that is coming should start at its first line, not wherever the previous
        // surface left the offset.
        readingScroll = 0
        pinnedToBottom = false
        // A recent screen capture becomes context for the question.
        //
        // Attached here rather than bound to a button on the preview card. Ⓐ was the obvious
        // candidate and is the wrong one: it means "activate what the ring is on" everywhere, and
        // the comment on the LT+Ⓨ binding above already argues that making Ⓐ contextual is how a
        // half-finished action gets committed by accident. This needs no new binding at all —
        // capturing a region and then talking to the agent is already two things you know how to
        // do, and the only missing part was that the second one ignored the first.
        var text = text
        if let cap = free.takeCapture() {
            text = "I captured a \(Int(cap.rect.width))×\(Int(cap.rect.height)) region of my "
                + "screen just before saying this. It is saved at \(cap.file.path) — Read that "
                + "image first, then answer.\n\n" + text
            Diag.log("agent: attached capture \(cap.file.lastPathComponent)")
        }
        // Speech starts clean for each run: leftover half-sentences from the previous answer
        // would otherwise be spoken as the preamble to this one.
        speech.stop()
        agentRun.start(prompt: text, cwd: cwd, sessionId: agentRun.lastSessionId,
                       uiPort: uiControl.port, uiToken: uiControl.token,
                       holdCommits: uiControl.holdCommits,
                       model: settings.model, effort: settings.effort, swear: settings.swear)
        voice?.liveText = ""
    }

    /// Main-thread stall detector. A 60Hz timer that reports when its OWN interval overruns.
    ///
    /// The right instrument for this bug. Walk duration stopped being the useful number once the
    /// walk moved off the main actor — a 500ms walk that blocks nothing is fine, and a 50ms one
    /// that blocks input is not. What the cursor and the D-pad actually care about is whether the
    /// main thread was available, which is exactly what a timer's own lateness measures.
    ///
    /// Env-gated because it logs, and logging in a stall detector would otherwise be its own
    /// small contribution to stalling.
    private var stallWatchdog: Timer?

    func startStallWatchdog() {
        guard ProcessInfo.processInfo.environment["MCW_STALL_TEST"] != nil else { return }
        var last = Date()
        var worst = 0
        var count = 0
        stallWatchdog = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { _ in
            MainActor.assumeIsolated {
                let now = Date()
                let ms = Int(now.timeIntervalSince(last) * 1000)
                last = now
                // 120ms ≈ 7 dropped frames: past the point where a moving cursor visibly hitches.
                if ms > 120 {
                    count += 1
                    worst = max(worst, ms)
                    Diag.log("stall: main thread unavailable \(ms)ms (worst \(worst)ms, \(count) so far)")
                }
            }
        }
    }

    /// Ⓧ on the Agents shelf. First press arms, second deletes.
    ///
    /// Only on Agents: a session is ours to delete, while a Slack DM, a PR or a Linear issue
    /// belongs to a service and to other people. Deleting those from a couch is not a feature.
    func deleteFocused() {
        guard section == .agents, let session = current else { return }
        guard armedForDelete == session.sessionId else {
            armedForDelete = session.sessionId
            Diag.log("session: armed \(session.sessionId.prefix(8)) — Ⓧ again to delete")
            // Disarms itself. An arming that persists is a trap: you press Ⓧ, wander off, come
            // back, press Ⓧ meaning to arm, and delete instead.
            let armed = session.sessionId
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                if self.armedForDelete == armed { self.armedForDelete = nil }
            }
            return
        }
        armedForDelete = nil
        let id = session.sessionId
        Diag.log("session: deleting \(id.prefix(8)) — \(session.title.prefix(40))")
        Task {
            do {
                guard let script = Bundle.main.resourceURL?
                    .appending(path: "sidecar/delete-session.mjs") else { return }
                let payload = try JSONSerialization.data(withJSONObject: ["sessionId": id])
                _ = try await Self.run(script: script, stdin: payload)
                // Drop it locally rather than reloading everything: a full reload re-reads every
                // transcript, and the shelf would visibly rebuild under the cursor.
                sessions.removeAll { $0.sessionId == id }
                regroup()
                Diag.log("session: deleted \(id.prefix(8))")
            } catch {
                Diag.log("session: delete failed — \(error.localizedDescription)")
            }
        }
    }

    /// Phrases that start a fresh conversation.
    ///
    /// Checked before dispatch, so the utterance that asks for a new session is not itself sent
    /// into the old one. Matched in code rather than by the model for the usual reason: getting
    /// this wrong either strands the thread or silently continues one you meant to leave.
    static func asksForNewSession(_ text: String) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return ["new session", "start a new session", "start new session", "new chat",
                "start a new chat", "fresh session", "fresh chat",
                "clear the session", "reset the session"].contains { t.contains($0) }
    }

    /// Phrases that mean "stage it, do not commit it". Substring matching on purpose: these
    /// arrive mid-sentence — "…and tell him hi but wait till I confirm".
    static func asksForConfirmation(_ text: String) -> Bool {
        let t = text.lowercased()
        return ["wait till i confirm", "wait until i confirm", "wait for me to confirm",
                "confirm first", "let me confirm", "let me check", "let me review",
                "don't send", "dont send", "do not send", "ask me first",
                "before you send", "check with me"].contains { t.contains($0) }
    }

    func handleTranscript(_ text: String, wasCommand: Bool) {
        // Dictation waits for Ⓐ — including in free mode, which used to insert
        // straight into the other app. That broke D10 in the one place it matters
        // most, since the text lands in someone else's document, and it also meant
        // the transcript cleared itself before you could read it back.
        guard wasCommand else {
            // Dictation still waits for Ⓐ (D10). The rewrite happens HERE rather than at confirm
            // time so the styled version is what you read before inserting it — confirming text and
            // then having it change underneath would be the worst of both.
            if styleArmed { restyle(text) }
            return
        }
        // Nothing said (or only noise): not a command. Guards the agent against an empty prompt.
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            voice?.liveText = ""
            return
        }
        // NOT recorded here. Commands were the first thing the history collected and that was the
        // wrong half of the trigger: a command is already a thing that happened, while a DICTATION
        // is text you may want again — a name, an address, a paragraph you got right the first
        // time. That lives on confirmTranscript, which is RT's path.
        // Rolling the conversation over is handled before dispatch, so the sentence asking for
        // a new session does not become the first turn of the old one.
        if Self.asksForNewSession(text) {
            agentRun.startNewSession()
            voice?.liveText = ""
            section = .chat
            Task { await chat.load(sessionId: nil) }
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
        case .nextRepo:    moveGroup(1)
        case .prevRepo:    moveGroup(-1)
        case .nextSession: moveItem(1)
        case .prevSession: moveItem(-1)
        case .scrollDown:  readingScroll = min(readingScroll + 120, readingExtent)
        case .scrollUp:    readingScroll = max(readingScroll - 120, 0)
        case .openSession: break     // no chat page to open yet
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
        // A finished answer owns the stick before free mode does, for the same reason it owns
        // Ⓑ: it is the frontmost thing on screen. Without this, scrolling a long reply while
        // out over another app scrolled that app instead and the text stayed unreachable.
        if free.active, !agentRun.finished { leftStickFree(y); return }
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
        // Leaving free mode when you pick a section of our own. Every section has a real page
        // now, so there is nothing left to hand off to an external app — the dict that used to do
        // that went away with the Browser tab.
        if free.active { exitFreeMode() }
        // Landing on GitHub re-pulls, so the list is current each time you open it
        // rather than frozen at launch.
        if target == .github { Task { await loadPRs() } }
        if target == .chat { Task { await chat.load(sessionId: agentRun.lastSessionId) } }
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
        let overflowed = extent > 1 && readingExtent <= 1
        readingExtent = extent
        // A conversation opens at its newest message; an ANSWER opens at its first word. Same
        // callback serves both surfaces, so the pin has to be off while the card is up or a
        // long reply would appear scrolled to its own end.
        if pinnedToBottom, !agentRun.finished { readingScroll = extent }
        if overflowed, agentRun.finished {
            Diag.log("agent: answer overflows the card — \(Int(extent))pt scrollable")
        }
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

    /// Internal rather than private: ChatClient spawns the transcript sidecar through the same
    /// path, and duplicating the node discovery and pipe handling would be two things to keep in
    /// step for no reason.
    static func run(script: URL, stdin: Data? = nil) async throws -> Data {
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
            // Preserve HOME/USER/LOGNAME and Homebrew PATH when launched from Finder/Dock/Spotlight,
            // otherwise sidecars spawning `claude` (e.g. restyle.mjs) lose login keychain OAuth access.
            p.environment = AgentRun.childEnvironment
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
