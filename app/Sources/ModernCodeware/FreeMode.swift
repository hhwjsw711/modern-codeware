import AVFoundation
import AppKit
import ApplicationServices
import Observation

/// Driving other applications through the Accessibility API.
///
/// Measured on Slack: 1037 nodes, 498 elements support `AXPress`, but only 111 have
/// real on-screen frames. The framed subset is what free mode navigates — an
/// element with no geometry cannot be pointed at, and most of the pressable
/// remainder is menu items that have no frame until their menu opens.
///
/// Text insertion is deliberately NOT done through AX: Slack's focused element is
/// an `AXGroup` with `AXValue settable: false`, which is Electron's contenteditable.
/// Clipboard plus a synthetic ⌘V is the only path that works generally — the same
/// conclusion Wispr Flow reached.
@Observable
@MainActor
final class FreeMode {
    /// @unchecked Sendable because AXUIElement is a thread-safe CoreFoundation type and every
    /// other field is a value. This is what lets a finished target list cross back from the
    /// background scan to the main actor.
    struct Target: Identifiable, @unchecked Sendable {
        let id = UUID()
        let element: AXUIElement
        let frame: CGRect          // screen coordinates, AX (top-left) origin
        let label: String
        let role: String
        /// Inside a web view. Chromium advertises `AXPress` on DOM nodes and then
        /// frequently does nothing with it, so web content is clicked instead.
        let inWebArea: Bool
        /// This is the app's keyboard focus, so typing lands here whatever its role
        /// claims — the only reliable signal for a composer that reports no text role.
        var isKeyboardFocus = false
    }

    private(set) var targets: [Target] = []
    private(set) var focus: Int = 0
    private(set) var appName: String = ""
    /// Without Accessibility trust every AX call fails and returns nothing. It is
    /// silent — no error, just an empty tree — so this has to be checked explicitly
    /// rather than inferred from "no targets found".
    private(set) var trusted = false
    private var previousFocusFrame: CGRect?
    var active = false {
        didSet {
            // Re-entering free mode always shows the ring; a dismiss applies to the
            // visit it happened in, not to every later one.
            if active { dismissed = false }
            active ? startPolling() : stopPolling()
        }
    }
    private var poll: Timer?
    private var frontmostObserver: NSObjectProtocol?
    private var becomeActiveObserver: NSObjectProtocol?
    /// PID of the app the ring is currently walking. Lets an app *change* reset
    /// focus to the top of the new tree, while a mere refresh of the same app leaves
    /// focus where the pad put it.
    private var currentPID: pid_t?

    /// Free mode follows the frontmost application: it is on exactly when some app
    /// other than ours is in front. Switching apps — by pad, by ⌘-Tab, by clicking
    /// the Dock — engages the ring automatically, and returning to our own window
    /// dismisses it. This is the couch invariant: the pad drives whatever is on
    /// screen, so there is no separate "enter free mode" gesture to remember.
    init() {
        // Another app coming forward: engage the ring on it. Measured: this fires
        // for other apps but NOT reliably for our own fullscreen window returning,
        // so leaving free mode rides on `didBecomeActive` below rather than on this.
        frontmostObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.frontmostChanged() }
        }
        // Our own window became key: we are home, so the ring must go regardless of
        // what the workspace notification did or did not say.
        becomeActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.active { self.active = false }
                self.currentPID = nil
            }
        }
    }

    /// The frontmost app changed. Turns free mode on for anyone but us, off for us.
    private func frontmostChanged() {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier != Bundle.main.bundleIdentifier else {
            if active { active = false }
            currentPID = nil
            return
        }
        if app.processIdentifier != currentPID {
            // A new app is a new context: start focus at the top of its tree rather
            // than anchoring to where the ring sat in the previous one, and show the
            // ring again even if it was dismissed over the last app.
            focus = 0
            previousFocusFrame = nil
            dismissed = false
            currentPID = app.processIdentifier
        }
        if !active { active = true }   // didSet starts polling
        refresh()
    }

    var focused: Target? {
        guard !dismissed, targets.indices.contains(focus) else { return nil }
        return targets[focus]
    }

    /// Ring deliberately hidden by Ⓑ. Distinct from "no targets found", and the
    /// reason `refresh` must not quietly re-anchor focus and bring it back.
    private(set) var dismissed = false

    /// Where the pad last put focus, regardless of whether the ring is drawn.
    ///
    /// Separate from `focused` because visibility and selection are different
    /// questions: scrolling and pressing need the selection, the ring needs the
    /// visibility. Conflating them made Ⓑ disable the stick.
    private var anchor: Target? {
        targets.indices.contains(focus) ? targets[focus] : nil
    }

    // MARK: Manual cursor

    /// Pointer driven straight from the right stick, bypassing target enumeration.
    ///
    /// The escape hatch. AX targeting is better when it works, but it cannot see canvas,
    /// custom-drawn controls, or anything an app declines to expose — and no amount of
    /// filter widening fixes an element that is not in the tree. Rather than pretend
    /// coverage is total, there is a way to just move the pointer.
    ///
    /// Latched rather than timed: it stays on until the D-pad asks for target navigation
    /// again. A timeout would mean the pointer stops being the thing Ⓐ acts on partway
    /// through aiming, which is the sort of mode ambiguity that makes a control untrusted.
    private(set) var cursorMode = false
    /// Readable so the overlay can draw the region band against it. The band has to follow the
    /// pointer live, which means the pointer's position is no longer private business.
    private(set) var cursor: CGPoint = .zero
    /// When the pointer last actually moved. Distinct from `cursorMode`, which latches — this is
    /// what "mid-gesture" really means, and it clears itself when the stick is let go.
    private var lastCursorMove = Date.distantPast

    /// Top-left origin, matching AX and CGEvent. Cocoa reports the mouse bottom-left.
    private static var pointerNow: CGPoint {
        let cocoa = NSEvent.mouseLocation
        let maxY = NSScreen.screens.first { $0.frame.origin == .zero }?.frame.maxY
            ?? NSScreen.screens.map(\.frame.maxY).max() ?? 0
        return CGPoint(x: cocoa.x, y: maxY - cocoa.y)
    }

    /// Desktop bounds in the same top-left space, so the pointer cannot be driven off
    /// into coordinates no display occupies.
    private static var pointerBounds: CGRect {
        let maxY = NSScreen.screens.first { $0.frame.origin == .zero }?.frame.maxY
            ?? NSScreen.screens.map(\.frame.maxY).max() ?? 0
        return NSScreen.screens.reduce(CGRect.null) { union, screen in
            union.union(CGRect(x: screen.frame.minX, y: maxY - screen.frame.maxY,
                               width: screen.frame.width, height: screen.frame.height))
        }
    }

    /// Called per frame while the right stick is deflected.
    func moveCursor(dx: CGFloat, dy: CGFloat) {
        if !cursorMode {
            cursorMode = true
            cursor = Self.pointerNow      // pick up wherever the pointer already is
            Diag.log("freemode: manual cursor engaged")
        }
        lastCursorMove = Date()
        let bounds = Self.pointerBounds
        cursor.x = min(max(cursor.x + dx, bounds.minX), bounds.maxX - 1)
        cursor.y = min(max(cursor.y + dy, bounds.minY), bounds.maxY - 1)
        CGWarpMouseCursorPosition(cursor)
        // Warping alone selects nothing while the button is down: a text view follows a drag by
        // the drag EVENTS, not by wherever the pointer has ended up, so the motion has to be
        // posted for the selection to extend.
        if dragging { post(.leftMouseDragged, at: cursor) }
    }

    private(set) var dragging = false
    private var dragOrigin: CGPoint = .zero

    /// Ⓐ held: the left button goes down and stays down, so moving the cursor selects.
    ///
    /// Ⓐ was already the click, and a click is a press followed by a release — so binding the
    /// release too costs no new button and makes the obvious gesture work: hold, sweep, let go. A
    /// tap still clicks, because a tap IS a down and an up in quick succession.
    func beginDrag() {
        dragging = true
        dragOrigin = cursor
        // A move first, then the press — the same lesson `click` already records: hit-testing runs
        // against where the app last saw the pointer, and a warp does not tell it anything. Without
        // this the button goes down against a stale position.
        post(.mouseMoved, at: cursor)
        post(.leftMouseDown, at: cursor)
    }

    func endDrag() {
        guard dragging else { return }
        dragging = false
        post(.leftMouseUp, at: cursor)
        let travelled = hypot(cursor.x - dragOrigin.x, cursor.y - dragOrigin.y)
        Diag.log(travelled < 3 ? "freemode: click at cursor"
                               : "freemode: dragged \(Int(travelled))px — selection")
        // The same adoption a plain click does: where you just worked is where the ring belongs.
        if let i = nearestIndex(to: CGRect(x: cursor.x, y: cursor.y, width: 1, height: 1)) {
            focus = i
            previousFocusFrame = targets[i].frame
        }
    }

    private func post(_ type: CGEventType, at point: CGPoint) {
        guard let e = CGEvent(mouseEventSource: CGEventSource(stateID: .combinedSessionState),
                              mouseType: type, mouseCursorPosition: point,
                              mouseButton: .left) else { return }
        // A text view reads clickCount to tell a click from a double-click from a drag, and a
        // synthetic event defaults to 0 — which is not "one click", it is "no click", so the press
        // was being posted as something no text view treats as the start of a selection.
        e.setIntegerValueField(.mouseEventClickState, value: 1)
        // Explicit, for the reason every other synthetic event here needs it: the combined session
        // source inherits whatever modifiers are physically held, and an ambient Command turns a
        // text selection into something else entirely.
        e.flags = []
        e.post(tap: .cghidEventTap)
    }

    /// The four arrow keys. What the D-pad sends in free mode — see the note at its binding for
    /// why this replaced spatial ring movement.
    func sendArrow(_ direction: Direction) {
        let code: CGKeyCode = switch direction {
            case .left: 123; case .right: 124; case .down: 125; case .up: 126
        }
        postKey(code)
        Diag.log("freemode: arrow \(direction) → \(appName)")
    }

    /// Bundle id of whatever is in front, for looking up its per-app chords. Read at use rather
    /// than cached: free mode follows the frontmost app, so a cached value is wrong the moment you
    /// switch, which would run Slack's actions against Chrome.
    var frontmostBundleID: String {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
    }

    /// Send a keystroke by keycode. The per-app chords are mostly the app's own shortcuts, and this
    /// is the whole implementation of that — no accessibility tree involved, so it works even where
    /// the walk is truncated.
    func sendRawKey(_ code: CGKeyCode, flags: CGEventFlags) {
        postKey(code, flags: flags)
    }

    /// Click the nearest target to the cursor matching a role set, and optionally a label substring.
    ///
    /// Returns whether anything was hit, so the caller can say so. That return is the point: this is
    /// the fragile kind of action — a label match breaks when an app relabels a control — and a
    /// spatial miss has to be reported rather than looking like a press that did nothing.
    func clickNearestCursor(roles: Set<String>, contains: String?,
                            modifiers: CGEventFlags = []) -> Bool {
        let needle = contains?.lowercased()
        let candidates = targets.enumerated().filter { _, t in
            guard roles.contains(t.role) else { return false }
            guard let needle else { return true }
            return t.label.lowercased().contains(needle)
        }
        guard let best = candidates.min(by: {
            hypot($0.element.frame.midX - cursor.x, $0.element.frame.midY - cursor.y)
                < hypot($1.element.frame.midX - cursor.x, $1.element.frame.midY - cursor.y)
        }) else { return false }
        Diag.log("freemode: nearest '\(best.element.label.prefix(30))' "
                 + "(\(best.element.role)) at \(Int(best.element.frame.midX)),"
                 + "\(Int(best.element.frame.midY))")
        focus = best.offset
        previousFocusFrame = best.element.frame
        click(best.element.frame, modifiers: modifiers)
        return true
    }

    /// Ⓐ while the cursor is being driven by hand.
    func clickCursor() {
        click(CGRect(x: cursor.x, y: cursor.y, width: 0, height: 0))
        // Adopt whatever is nearest as the selection. Clicking somewhere is a statement about
        // where you are working, so the ring should agree with the pointer afterwards rather than
        // still sitting wherever the D-pad left it — and Ⓑ, Ⓨ and the AX press all read that
        // selection.
        if let i = nearestIndex(to: CGRect(x: cursor.x, y: cursor.y, width: 1, height: 1)) {
            focus = i
            previousFocusFrame = targets[i].frame
            Diag.log("freemode: click at cursor → adopted '\(targets[i].label.prefix(24))'")
        } else {
            Diag.log("freemode: click at cursor")
        }
    }

    /// Any D-pad input means "go back to targets".
    func exitCursorMode() {
        guard cursorMode else { return }
        cursorMode = false
        Diag.log("freemode: manual cursor released")
    }

    /// True while the stick is actively scrolling, so the ring can get out of the way
    /// of the thing you are reading. Cleared shortly after the stick stops rather than
    /// on release: the scroller fires in bursts and flickering the ring between them
    /// would be worse than either state.
    private(set) var scrolling = false
    private var scrollIdle: Timer?

    private func markScrolling() {
        if !scrolling { scrolling = true }
        scrollIdle?.invalidate()
        scrollIdle = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.scrolling = false }
        }
    }

    /// The other app redraws constantly, so a captured element list is stale almost
    /// immediately. Polling is crude but the AX walk measured 0.26s on Slack, and
    /// there is no notification that covers "anything moved".
    private func startPolling() {
        stopPolling()
        poll = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Not DURING a movement — but keyed on recent motion, not on cursorMode.
                //
                // cursorMode is latched: it stays on until the D-pad asks for targets again. So
                // gating on it stopped polling for as long as the pointer stayed engaged, which
                // the log showed as a ten-second gap with no walks at all and a tree going
                // quietly stale. Recent motion self-clears.
                guard Date().timeIntervalSince(self.lastCursorMove) > 0.4 else { return }
                self.refresh()
            }
        }
    }
    private func stopPolling() { poll?.invalidate(); poll = nil }

    // MARK: Enumeration

    nonisolated private static let targetCap = 900

    /// Roles that can receive dictated text.
    nonisolated static let textual: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox"]

    nonisolated private static let actionable: Set<String> = [
        "AXButton", "AXTextField", "AXTextArea", "AXLink", "AXCheckBox",
        "AXRadioButton", "AXPopUpButton", "AXRow", "AXCell", "AXComboBox",
        "AXSlider", "AXDisclosureTriangle", "AXTabGroup",
    ]

    /// Asks once, with the system prompt. Ad-hoc signing changes the code hash on
    /// every rebuild, so macOS revokes this repeatedly during development —
    /// re-checked on every entry to free mode rather than cached at launch.
    @discardableResult
    func checkTrust(prompt: Bool) -> Bool {
        if prompt {
            // The global is a `var` in the C header, so Swift 6 will not let it be
            // read from an isolated context. Its value is stable and documented.
            let promptKey = "AXTrustedCheckOptionPrompt" as CFString
            trusted = AXIsProcessTrustedWithOptions([promptKey: true] as CFDictionary)
        } else {
            trusted = AXIsProcessTrusted()
        }
        // On change only. This is polled every 1.5s and the answer is the same every time: it
        // had written 31,821 identical lines, about a fifth of the whole log, burying the events
        // the log exists to show.
        if loggedTrust != trusted {
            loggedTrust = trusted
            Diag.log("freemode: accessibility trusted = \(trusted)")
        }
        return trusted
    }

    private var loggedTrust: Bool?

    /// A scan is in flight. Without this, a slow tree would queue scans behind one another as
    /// the 1.5s timer keeps firing.
    private var scanning = false

    /// Kick off a scan. Returns immediately.
    ///
    /// The walk runs OFF the main actor, which is the entire point. Measured on this machine:
    /// Slack 102ms median, Chrome 202ms, Claude 332ms with a 522ms worst case — and it ran on
    /// the main actor every 1.5s, so that was precisely how long the cursor and the D-pad froze
    /// for. Target count does not predict the cost: Claude has the fewest targets and is three
    /// times slower than Slack, because its tree is Electron's.
    ///
    /// AXUIElement calls are thread-safe synchronous IPC, so the walk is safe to move; what must
    /// not move is anything touching `@MainActor` state — hence a static scan that takes a pid
    /// and hands back a plain array.
    func refresh() {
        guard checkTrust(prompt: false) else {
            targets = []
            return
        }
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
        appName = app.localizedName ?? ""
        guard !scanning else { return }
        scanning = true
        let pid = app.processIdentifier
        // The visible desktop, snapshot here because reading NSScreen needs the main actor, and
        // handed to the walk so it can cull. An element no display contains is one the pointer
        // cannot reach — spending a walk slot on it is what made Chrome, Messages and Finder blind
        // past 900 nodes, because off-screen DOM filled the cap before the visible UI was reached.
        let visible = Self.pointerBounds
        Task.detached(priority: .userInitiated) {
            let started = Date()
            let found = Self.scan(pid: pid, visible: visible)
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            await MainActor.run { self.adopt(found, walkMs: ms) }
        }
    }

    /// The walk, with no actor affinity. Everything it calls is `nonisolated`.
    nonisolated private static func scan(pid: pid_t, visible: CGRect) -> [Target] {
        let root = AXUIElementCreateApplication(pid)
        var found: [Target] = []
        walk(root, depth: 0, visible: visible, into: &found)
        // Focus is added AFTER the cull and unconditionally: a field scrolled a hair off the top
        // edge is still the thing you are typing into, so the cull must never be what loses it.
        addFocusedElement(of: root, to: &found)
        return found
    }

    /// Take a finished scan. Ordering, focus re-anchoring and logging stay here because they
    /// touch published state — but they are cheap next to the walk.
    private func adopt(_ found: [Target], walkMs: Int) {
        scanning = false

        // Reading order: top to bottom, then left to right. Gives D-pad a sane
        // default even before the spatial search runs.
        targets = found.sorted {
            abs($0.frame.minY - $1.frame.minY) > 8
                ? $0.frame.minY < $1.frame.minY
                : $0.frame.minX < $1.frame.minX
        }
        // Keep focus on the same element across refreshes where possible —
        // re-anchoring by index would make focus wander every 1.5s.
        if let previous = previousFocusFrame,
           let nearest = targets.enumerated().min(by: {
               hypot($0.element.frame.midX - previous.midX, $0.element.frame.midY - previous.midY)
                   < hypot($1.element.frame.midX - previous.midX, $1.element.frame.midY - previous.midY)
           }) {
            focus = nearest.offset
        } else {
            focus = min(focus, max(targets.count - 1, 0))
        }
        previousFocusFrame = focused?.frame
        // Role histogram, because "23 targets" says nothing about *which* 23 and a
        // probe running outside the app bundle sees a different tree than we do.
        let histogram = Dictionary(grouping: targets, by: \.role)
            .sorted { $0.value.count > $1.value.count }
            .map { "\($0.key.replacingOccurrences(of: "AX", with: ""))×\($0.value.count)" }
            .joined(separator: " ")
        // walkMs is the number that matters: this runs on the main actor every 1.5s, so it is
        // also the length of time input is frozen. Measured here rather than trusted from the
        // old out-of-process probe, which saw a different tree than the signed app does.
        // Truncation rides on this line rather than getting its own: it is a property of the
        // walk being described, and Chrome, Messages and Finder all reach the cap — so free mode
        // cannot see past it in those apps, and that has to be visible somewhere.
        let capped = targets.count >= Self.targetCap ? " — CAPPED, tree truncated" : ""
        Diag.log("freemode: \(appName) — \(targets.count) targets, focus \(focus), "
                 + "walk \(walkMs)ms — \(histogram)\(capped)")
        // Which text input, and where. A count cannot distinguish Slack's composer
        // from its search box, and an unreachable target and a mislocated one look
        // identical from the outside.
        for t in targets where Self.textual.contains(t.role) {
            let f = t.frame
            Diag.log("  input \(t.role) '\(t.label.prefix(28))' "
                     + "@\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))×\(Int(f.height))")
        }
    }

    /// Whatever holds keyboard focus is guaranteed selectable, whatever role it has.
    ///
    /// Slack's main message composer never appears in the walk — measured: a DM shows
    /// exactly one AXTextArea and it is the *thread reply* box in the other pane, with
    /// nothing at all between the Bold button at y=891 and the formatting toggle at
    /// y=1018 where the composer visibly is. So the most important target in the app
    /// was unreachable, and no role list can fix that because the composer is not
    /// advertising an interactive role at all.
    ///
    /// Focus is the right thing to trust here: it is by definition the element that
    /// receives typing, which is exactly what makes a target worth having.
    nonisolated private static func addFocusedElement(of root: AXUIElement, to out: inout [Target]) {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(root, kAXFocusedUIElementAttribute as CFString,
                                            &value) == .success,
              let element = value as! AXUIElement? else { return }
        let role = Self.string(element, kAXRoleAttribute) ?? ""
        guard let frame = Self.frame(element) else {
            Diag.log("  focused \(role) — no frame, cannot target")
            return
        }
        let label = Self.label(element)
        Diag.log("  focused \(role) '\(label.prefix(28))' "
                 + "@\(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))×\(Int(frame.height))")

        // The walk may already have it; two rings on one element would make the
        // D-pad appear to stall on a dead step.
        let duplicate = out.contains {
            abs($0.frame.minX - frame.minX) < 3 && abs($0.frame.minY - frame.minY) < 3
                && abs($0.frame.width - frame.width) < 3
        }
        guard !duplicate else { return }
        let fallback = role.hasPrefix("AX") ? String(role.dropFirst(2)) : role
        var target = Target(element: element, frame: frame,
                            label: label.isEmpty ? fallback : label, role: role,
                            // Clicked rather than pressed: it did not claim a role
                            // implying AXPress works, so do not rely on it.
                            inWebArea: true)
        target.isKeyboardFocus = true
        out.append(target)
    }

    nonisolated private static func walk(_ element: AXUIElement, depth: Int, visible: CGRect,
                      inWeb: Bool = false, into out: inout [Target]) {
        // Raised with the filter: admitting interactive roles outright finds far more
        // than the AXPress gate did, and Chrome measured 498 pressable nodes alone.
        // Truncation is logged rather than silent — a capped walk that looks complete
        // is how you end up hunting for an element that was never in the list.
        // Silent here. Logging the cap at the point it is reached wrote a line per REMAINING
        // node: once the count reaches the cap it stays there, so `count == cap` is true on
        // every later visit, and one capped walk of Chrome emitted 2,179 identical lines. The
        // truncation is reported once, on the line below that already describes the walk.
        if out.count >= Self.targetCap { return }
        if depth > 60 { return }
        let role = Self.string(element, kAXRoleAttribute) ?? ""
        let web = inWeb || role == "AXWebArea"
        let frame = Self.frame(element)
        // Off-screen and its subtree with it. A container clips its children, so a container no
        // display contains has children no display contains — and this prune, not the target
        // skip below, is what makes the walk FASTER: Chrome's off-screen DOM is thousands of
        // nodes, and descending into it to reject each one leaf-by-leaf is most of the walk time.
        // Only when a real frame says so: a frameless group (many AXGroups report none) still
        // descends, because its children carry the frames that decide.
        if let frame, !frame.intersects(visible) { return }
        // An interactive role is admitted on the role alone. Requiring AXPress as
        // well was wrong in both directions: Slack's message composer and its DM
        // rows do not advertise it, so they were unreachable — the two things Noah
        // could not select — while Chromium advertises it on DOM nodes and then
        // no-ops it. Everything here is clicked by position anyway, so what matters
        // is that the element is interactive and has a frame, not what it claims.
        if let frame, Self.actionable.contains(role) || Self.canPress(element) {
            // Many Electron elements have no title at all; the role is a poor
            // label but an empty ring caption is worse.
            let text = Self.label(element)
            let fallback = role.hasPrefix("AX") ? String(role.dropFirst(2)) : role
            out.append(Target(element: element, frame: frame,
                              label: text.isEmpty ? fallback : text, role: role,
                              inWebArea: web))
        }
        for child in Self.children(element) {
            walk(child, depth: depth + 1, visible: visible, inWeb: web, into: &out)
        }
    }

    // MARK: Navigation

    enum Direction { case up, down, left, right }

    /// Spatial, not index-based. Moving right should land on what is visually to the
    /// right, which reading order only approximates.
    func move(_ direction: Direction) {
        exitCursorMode()
        guard targets.count > 1 else { return }
        // The first nudge after Ⓑ re-acquires rather than moving, and comes back
        // where the ring was instead of at the top of the tree.
        if dismissed {
            dismissed = false
            if let frame = previousFocusFrame, let nearest = nearestIndex(to: frame) {
                focus = nearest
            }
            return
        }
        guard let current = focused else { return }
        defer { previousFocusFrame = focused?.frame }
        let from = CGPoint(x: current.frame.midX, y: current.frame.midY)

        var best: (index: Int, cost: CGFloat)?
        for (i, candidate) in targets.enumerated() where i != focus {
            let to = CGPoint(x: candidate.frame.midX, y: candidate.frame.midY)
            let dx = to.x - from.x, dy = to.y - from.y

            let along: CGFloat, across: CGFloat
            switch direction {
            case .right: along = dx;  across = abs(dy)
            case .left:  along = -dx; across = abs(dy)
            case .down:  along = dy;  across = abs(dx)
            case .up:    along = -dy; across = abs(dx)
            }
            guard along > 4 else { continue }
            // Perpendicular drift is penalised hard, so "right" does not jump to
            // something far above that happens to be slightly rightward.
            let cost = along + across * 3
            if best == nil || cost < best!.cost { best = (i, cost) }
        }
        if let best {
            let to = targets[best.index]
            Diag.log("freemode: \(direction) from \(current.label.prefix(20).description) "
                     + "y=\(Int(current.frame.midY)) -> \(to.label.prefix(20).description) y=\(Int(to.frame.midY))")
            focus = best.index
        } else {
            Diag.log("freemode: \(direction) — no candidate from y=\(Int(current.frame.midY))")
        }
    }

    // MARK: Actuation

    func press() {
        guard let target = focused else { return }

        // Text fields want focus, not activation, so that dictation lands in them.
        let wantsClick = target.inWebArea
            || target.role == "AXTextField" || target.role == "AXTextArea"

        if wantsClick {
            click(target.frame)
            Diag.log("freemode: click \(target.label.prefix(30)) (\(target.role))")
        } else {
            let result = AXUIElementPerformAction(target.element, kAXPressAction as CFString)
            if result == .success {
                Diag.log("freemode: press \(target.label.prefix(30)) -> ok")
            } else {
                // Advertised but refused. Clicking is the last thing that works.
                Diag.log("freemode: press \(target.label.prefix(30)) failed \(result.rawValue) — clicking")
                click(target.frame)
            }
        }
        // The action usually changes the UI, so the index is stale immediately.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { self.refresh() }
    }

    /// Synthetic click at the element's centre.
    ///
    /// CGEvent mouse coordinates share AX's global top-left space, so the frame
    /// needs no conversion here — unlike the overlay, which draws in Cocoa space.
    /// A click, with modifiers stated explicitly rather than inherited.
    ///
    /// `flags` is assigned on every event even when empty, and that is the point.
    /// `.combinedSessionState` inherits the CURRENT modifier state, so any Command left set —
    /// by our own synthetic ⌘V or ⌘A, or by a key being held — silently turned every click into
    /// ⌘-click. In a browser that means "open in a new tab", which is exactly the symptom:
    /// pressing Ⓐ on a link or the + button spawned a tab instead of following it. Ambient
    /// modifier state is never what a synthetic click wants.
    private func click(_ frame: CGRect, modifiers: CGEventFlags = []) {
        let point = CGPoint(x: frame.midX, y: frame.midY)
        let source = CGEventSource(stateID: .combinedSessionState)

        CGWarpMouseCursorPosition(point)
        // Warping moves the cursor WITHOUT generating a move event, so Chromium's
        // hit-test state stays where it last saw the pointer and the click lands
        // there instead — which is why links appeared to do nothing. An explicit
        // mouseMoved updates it first.
        for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
            guard let event = CGEvent(mouseEventSource: source, mouseType: type,
                                      mouseCursorPosition: point, mouseButton: .left)
            else { continue }
            event.flags = modifiers
            event.post(tap: .cghidEventTap)
        }
    }

    /// LT + Ⓐ. Command-click, which every browser reads as "open in a new tab" — so the modifier
    /// that used to leak in by accident is now the deliberate way to ask for it.
    func pressNewTab() {
        guard let target = focused ?? anchor else { return }
        Diag.log("freemode: cmd-click (new tab) '\(target.label.prefix(28))'")
        click(target.frame, modifiers: .maskCommand)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { self.refresh() }
    }

    /// Scroll wheel events at the focused element.
    ///
    /// Deliberately not AX: finding the scrollable ancestor and driving its
    /// scrollbar value works for native scroll areas and not for web content, while
    /// a wheel event works for both because it is what a real mouse sends.
    func scroll(by delta: Int) {
        // Where the pointer is, if the pointer is what you are using.
        //
        // A wheel event is delivered by cursor position, so the cursor is already a complete
        // address — nothing has to be selected first. Requiring an element meant pointing at a
        // pane and then D-padding through a gallery of targets to find one inside it before the
        // stick would scroll there, which is backwards: you had already said where you meant.
        //
        // Outside cursor mode it stays `anchor`, NOT `focused`: Ⓑ hides the ring, it does not
        // forget where you were, and reading `focused` there once killed scrolling outright.
        let point: CGPoint
        if cursorMode {
            point = cursor
        } else {
            guard let target = anchor else { return }
            point = CGPoint(x: target.frame.midX, y: target.frame.midY)
        }
        markScrolling()
        let source = CGEventSource(stateID: .combinedSessionState)
        CGWarpMouseCursorPosition(point)
        guard let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel,
                                  wheelCount: 1, wheel1: Int32(delta), wheel2: 0, wheel3: 0)
        else { return }
        // Wheel events are delivered by cursor position, so this has to match the
        // warp above.
        event.location = point
        event.post(tap: .cghidEventTap)
    }

    /// Ⓑ — layered dismiss, resolved by what is actually on screen rather than by a
    /// mode flag.
    ///
    /// With a ring up, Ⓑ means "yes, that one, stop drawing on top of it" — you have
    /// found the thing and the overlay is now in the way. With no ring it passes
    /// Escape to the app, which is what closes a menu or cancels a field.
    func back() {
        if focused != nil {
            previousFocusFrame = focused?.frame
            dismissed = true
            Diag.log("freemode: ring dismissed")
            return
        }
        escape()
    }

    /// Index of the target nearest a point. Used to restore focus after Ⓑ.
    private func nearestIndex(to frame: CGRect) -> Int? {
        let point = CGPoint(x: frame.midX, y: frame.midY)
        return targets.enumerated().min(by: {
            hypot($0.element.frame.midX - point.x, $0.element.frame.midY - point.y)
          < hypot($1.element.frame.midX - point.x, $1.element.frame.midY - point.y)
        })?.offset
    }

    /// Ⓨ. Pastes what is already on the clipboard, leaving it alone afterwards —
    /// unlike `insert`, which borrows the clipboard and puts it back. Text copied on
    /// our side has no other way into the other app, since there is no keyboard.
    func pasteClipboard() {
        // Anything on the board, not just text.
        //
        // This used to require `string(forType: .string)` and return early without it, which made
        // Ⓨ a paste that silently refused every clipboard it could not read as characters — most
        // visibly an image from a region capture, where ⌘V by hand worked and Ⓨ did nothing. The
        // keystroke is generic; the gate in front of it was not, so the gate is what was wrong.
        let board = NSPasteboard.general
        guard let items = board.pasteboardItems, !items.isEmpty else {
            Diag.log("freemode: paste skipped — clipboard empty")
            return
        }
        postPaste()
        Diag.log("freemode: pasted \(Self.describe(board)) into \(appName)")
    }

    /// What is on the clipboard, in a word. Named by kind rather than counted in characters
    /// because the previous log line could only describe text, which is the same blind spot that
    /// produced the bug above.
    nonisolated private static func describe(_ board: NSPasteboard) -> String {
        let types = Set(board.pasteboardItems?.flatMap { $0.types } ?? [])
        if types.contains(.fileURL) { return "a file" }
        if types.contains(.png) || types.contains(.tiff) { return "an image" }
        if let text = board.string(forType: .string) { return "\(text.count) chars" }
        return "\(types.count) unknown flavour\(types.count == 1 ? "" : "s")"
    }

    /// ⌘V to whatever holds keyboard focus. Deliberately not aimed at `focused` —
    /// the ring tracks what the *pad* has selected, which is not necessarily what has
    /// the caret, and typing into the wrong field is worse than doing nothing.
    func postPaste() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let v: CGKeyCode = 9   // 'v'
        let down = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    /// Escape is what closes a menu, dismisses a dialog, or cancels a field — the
    /// natural counterpart to Ⓐ activating something.
    func escape() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let key: CGKeyCode = 53   // esc
        CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true)?
            .post(tap: .cghidEventTap)
        CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false)?
            .post(tap: .cghidEventTap)
        Diag.log("freemode: escape")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.refresh() }
    }

    // MARK: Agent control surface

    /// A frozen copy of `targets`, plus the generation that identifies it.
    ///
    /// The agent addresses targets by index, and a *live* index is meaningless here: the
    /// tree is re-walked every 1.5s and re-sorted into reading order, so by the time a
    /// decision arrives the list has moved. Freezing is the same fix the deleted plan
    /// executor used; the difference is that the generation is now part of the protocol, so
    /// a stale index is refused rather than silently landing on whatever moved into place.
    private(set) var snapshot: [Target] = []
    private(set) var snapshotGeneration = 0

    /// Freeze the current tree for the agent. Polling stops while a snapshot is held, so
    /// the thing the agent was told about does not change underneath it.
    @discardableResult
    func freezeSnapshot() -> (targets: [Target], generation: Int) {
        refresh()
        stopPolling()
        snapshot = targets
        snapshotGeneration += 1
        Diag.log("agent-ui: snapshot \(snapshotGeneration) — \(snapshot.count) targets in \(appName)")
        return (snapshot, snapshotGeneration)
    }

    /// Anything that changes the screen invalidates the snapshot: the agent must look again
    /// before it can act again.
    private func invalidateSnapshot() {
        snapshot = []
        snapshotGeneration += 1
        if active { startPolling() }
    }

    enum ControlError: Error {
        case staleSnapshot(current: Int)
        case noSuchTarget(count: Int)
        case ambiguous([(index: Int, label: String, role: String)])
        case notTrusted
        case blockedPendingConfirmation(String)
    }

    /// Click a target from the frozen snapshot. Refuses a stale generation outright.
    func clickSnapshot(index: Int, generation: Int) throws {
        guard checkTrust(prompt: false) else { throw ControlError.notTrusted }
        guard generation == snapshotGeneration else {
            throw ControlError.staleSnapshot(current: snapshotGeneration)
        }
        guard snapshot.indices.contains(index) else {
            throw ControlError.noSuchTarget(count: snapshot.count)
        }
        let target = snapshot[index]
        Diag.log("agent-ui: click [\(index)] \(target.role) '\(target.label)'")
        click(target.frame)
        invalidateSnapshot()
    }

    /// Resolve a human label to exactly one snapshot index.
    ///
    /// More than one match is an error rather than a best guess — Noah works with two
    /// Alexes, and picking the wrong one sends a message to the wrong person. The decision
    /// is made here rather than by the model, because a model's claim that it picked right
    /// is exactly the claim that cannot be checked.
    func resolve(label query: String) throws -> Int {
        let needle = query.lowercased()
        let hits = snapshot.enumerated().filter { $0.element.label.lowercased().contains(needle) }
        if hits.isEmpty { throw ControlError.noSuchTarget(count: snapshot.count) }
        if hits.count > 1 {
            // Exact match wins over substrings: "Alex" among "Alex" and "Alexandra" is not
            // ambiguous, but among two different Alexes it is.
            let exact = hits.filter { $0.element.label.lowercased() == needle }
            if exact.count == 1 { return exact[0].offset }
            throw ControlError.ambiguous(hits.map {
                (index: $0.offset, label: $0.element.label, role: $0.element.role)
            })
        }
        return hits[0].offset
    }

    /// Click a raw screen point — the escape hatch for anything AX cannot see, the same
    /// gap the right-stick pointer exists for.
    func clickPoint(x: CGFloat, y: CGFloat) throws {
        guard checkTrust(prompt: false) else { throw ControlError.notTrusted }
        Diag.log("agent-ui: click point \(Int(x)),\(Int(y))")
        click(CGRect(x: x, y: y, width: 0, height: 0))
        invalidateSnapshot()
    }

    /// Type text into whatever holds keyboard focus, borrowing the clipboard and putting it
    /// back. Clipboard + ⌘V is not a shortcut: AX insertion does not work on Electron —
    /// Slack's focused element is an `AXGroup` with `AXValue settable: false` — so this is
    /// the only path that works generally.
    func insert(_ text: String) {
        let pasteboard = NSPasteboard.general
        let saved = pasteboard.string(forType: .string)
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        postPaste()
        Diag.log("agent-ui: typed \(text.count) chars into \(appName)")
        // Restore once the paste has been consumed, so we do not eat what was there.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            if let saved {
                pasteboard.clearContents()
                pasteboard.setString(saved, forType: .string)
            }
        }
        invalidateSnapshot()
    }

    /// Press a named key with optional modifiers.
    /// Ⓧ out in another app: delete backwards, like the key it is standing in for.
    ///
    /// Ⓧ means "delete what is in front of you" everywhere; only the object changes. On our own
    /// shelf that object is a session, and out here it is the character before the caret — the
    /// one correction a dictated sentence always needs, with no keyboard to reach for.
    /// Is the thing we are pointing at a text field the app is actually typing into?
    ///
    /// Both halves matter. A textual ROLE alone is not enough — Slack's composer reports no text
    /// role at all and is reachable only as the keyboard-focus element — and keyboard focus alone
    /// is not enough either, since some apps report a container as focused. Either signal
    /// qualifies, because between them they cover the cases that actually occur.
    var editingText: Bool {
        guard let t = anchor else { return false }
        return t.isKeyboardFocus || Self.textual.contains(t.role)
    }

    /// D-pad inside a field: move the caret, not the ring.
    ///
    /// Overriding target navigation here is the point. Once there is a caret, up/down/left/right
    /// obviously mean "move within this text" — walking the accessibility tree instead is the
    /// surprising reading. The right-stick cursor and Ⓑ are both still ways out, so this cannot
    /// trap you in a field.
    func moveCaret(_ direction: Direction) {
        let code: CGKeyCode
        switch direction {
        case .left: code = 123
        case .right: code = 124
        case .down: code = 125
        case .up: code = 126
        }
        postKey(code)
    }

    /// Return. Enter in a composer is Send in most chat apps, which is why it is bound to a chord
    /// rather than to a bare face button — the same reasoning the deleted plan executor used when
    /// it treated `key: enter` as a committing step.
    func sendReturn() {
        Diag.log("freemode: return")
        postKey(36)
    }

    func sendBackspace() {
        postKey(51)
    }

    /// Right click at the cursor, or at the ring if the pointer is not driving.
    ///
    /// On L3 rather than an LT chord: it is a click VARIANT, so it belongs on a stick press next to
    /// the other one, and the LT family is already spoken for. A context menu is most of what makes
    /// a browser usable — copy link, open image, back — and there was no way to raise one.
    /// L3, which means one of three things depending on what is already going on.
    ///
    /// A stick press is a scarce binding, and these three never overlap: you cannot be composing
    /// a region and wanting a context menu at the same instant, and while a recording runs the
    /// only thing worth pressing is stop. Layering them keeps the gesture short — R3 to fix a
    /// corner, aim, L3 to roll — instead of spending another button on it.
    func pressStick() {
        if recording != nil { stopRecording(); return }
        if let corner = captureCorner { startRecording(from: corner); return }
        rightClick()
    }

    func rightClick() {
        let point: CGPoint
        if cursorMode {
            point = cursor
        } else if let t = anchor {
            point = CGPoint(x: t.frame.midX, y: t.frame.midY)
        } else { return }
        Diag.log("freemode: right click at \(Int(point.x)),\(Int(point.y))")
        let source = CGEventSource(stateID: .combinedSessionState)
        CGWarpMouseCursorPosition(point)
        for type in [CGEventType.mouseMoved, .rightMouseDown, .rightMouseUp] {
            guard let e = CGEvent(mouseEventSource: source, mouseType: type,
                                  mouseCursorPosition: point, mouseButton: .right)
            else { continue }
            // Explicit empty flags, for the same reason the left click needs them: an inherited
            // Command would turn this into something else entirely.
            e.flags = []
            e.post(tap: .cghidEventTap)
        }
        // A menu changes the tree completely, so re-read rather than keep a stale target list.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.refresh() }
    }

    /// LT + Ⓧ: clear the whole field. ⌘A then delete, because an empty composer is two
    /// operations and doing only the first leaves the text selected and still there.
    func clearField() {
        Diag.log("freemode: clear field")
        postKey(0, flags: .maskCommand)   // ⌘A
        postKey(51)
    }

    func sendKey(_ name: String, mods: [String]) throws {
        guard checkTrust(prompt: false) else { throw ControlError.notTrusted }
        guard let code = Self.keyCodes[name.lowercased()] else {
            throw ControlError.noSuchTarget(count: 0)
        }
        var flags: CGEventFlags = []
        for m in mods.map({ $0.lowercased() }) {
            switch m {
            case "cmd", "command": flags.insert(.maskCommand)
            case "shift":          flags.insert(.maskShift)
            case "opt", "option", "alt": flags.insert(.maskAlternate)
            case "ctrl", "control": flags.insert(.maskControl)
            default: break
            }
        }
        Diag.log("agent-ui: key \(mods.joined(separator: "+"))\(mods.isEmpty ? "" : "+")\(name)")
        postKey(code, flags: flags)
        invalidateSnapshot()
    }

    /// Scroll at a snapshot target, or wherever the pointer already is.
    func scrollAt(index: Int?, by dy: Int) throws {
        guard checkTrust(prompt: false) else { throw ControlError.notTrusted }
        let point: CGPoint
        if let index {
            guard snapshot.indices.contains(index) else {
                throw ControlError.noSuchTarget(count: snapshot.count)
            }
            point = CGPoint(x: snapshot[index].frame.midX, y: snapshot[index].frame.midY)
        } else {
            point = Self.pointerNow
        }
        CGWarpMouseCursorPosition(point)
        let source = CGEventSource(stateID: .combinedSessionState)
        guard let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel,
                                  wheelCount: 1, wheel1: Int32(dy), wheel2: 0, wheel3: 0)
        else { return }
        // Wheel events are delivered by cursor position, so this has to match the warp.
        event.location = point
        event.post(tap: .cghidEventTap)
        Diag.log("agent-ui: scroll \(dy)")
        invalidateSnapshot()
    }

    /// Bring an app forward by display name or bundle id. Name lookup first, because "open
    /// Slack" is what gets said — bundle ids are not spoken.
    func activate(appNamed name: String) -> Bool {
        if name.contains("."), NSWorkspace.shared
            .urlForApplication(withBundleIdentifier: name) != nil {
            activate(bundleID: name)
            return true
        }
        let candidates = ["/Applications/\(name).app", "/System/Applications/\(name).app"]
        for path in candidates where FileManager.default.fileExists(atPath: path) {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path),
                                               configuration: config) { _, _ in
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(900))
                    self.refresh()
                }
            }
            Diag.log("agent-ui: activate \(name)")
            invalidateSnapshot()
            return true
        }
        // Already running under a different display name (e.g. "Google Chrome" vs "Chrome").
        if let running = NSWorkspace.shared.runningApplications.first(where: {
            ($0.localizedName ?? "").lowercased() == name.lowercased()
        }), let bundle = running.bundleIdentifier {
            activate(bundleID: bundle)
            return true
        }
        Diag.log("agent-ui: no app named '\(name)'")
        return false
    }

    /// Everything readable on screen, in reading order.
    ///
    /// A separate walk from `refresh()` on purpose. That one answers "what can Ⓐ click", so it
    /// admits only interactive roles — which means message bubbles, article text and chat
    /// history are invisible to it. Measured on X/Twitter DMs: the agent could open the
    /// conversation and scroll it but not read a single message, because the bodies are
    /// `AXStaticText` and nothing static was ever collected. Pointing and reading are
    /// different questions and need different filters.
    ///
    /// This is reading another app's UI, which is exactly what D2 assigns to AX — the rule it
    /// draws is against screen-scraping *our own* content, where we have a real data path.
    func readableText(limit: Int = 500) -> [(text: String, role: String, y: Int)] {
        guard checkTrust(prompt: false),
              let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier != Bundle.main.bundleIdentifier else { return [] }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        var out: [(text: String, role: String, y: Int)] = []
        var seen = Set<String>()
        collectText(root, depth: 0, limit: limit, seen: &seen, into: &out)
        // Reading order. Same 8pt row tolerance the target walk uses, so wrapped lines that
        // sit on one visual row stay together.
        return out.sorted {
            abs($0.y - $1.y) <= 8 ? false : $0.y < $1.y
        }
    }

    /// Roles whose value or title IS content rather than a control's name.
    private static let textual2: Set<String> = [
        "AXStaticText", "AXTextArea", "AXTextField", "AXHeading", "AXParagraph", "AXCell",
    ]

    private func collectText(_ element: AXUIElement, depth: Int, limit: Int,
                             seen: inout Set<String>,
                             into out: inout [(text: String, role: String, y: Int)]) {
        if out.count >= limit || depth > 60 { return }
        let role = Self.string(element, kAXRoleAttribute) ?? ""
        if Self.textual2.contains(role) {
            // Value first: for static text the value is the sentence, while the title is
            // usually empty or a duplicate.
            let raw = Self.string(element, kAXValueAttribute)
                ?? Self.string(element, kAXTitleAttribute)
                ?? Self.string(element, kAXDescriptionAttribute) ?? ""
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            // Deduped because AX frequently exposes the same string on a wrapper and its
            // child, which doubles every message in a thread.
            if text.count > 1, !seen.contains(text) {
                seen.insert(text)
                let y = Int(Self.frame(element)?.midY ?? 0)
                out.append((text: text, role: role, y: y))
            }
        }
        for child in Self.children(element) {
            collectText(child, depth: depth + 1, limit: limit, seen: &seen, into: &out)
        }
    }

    /// First corner of a region capture, if one is pending.
    private(set) var captureCorner: CGPoint?

    /// The result of a capture, held briefly so it can be SEEN.
    ///
    /// The system's own screenshot puts a thumbnail in the corner of the screen for a few
    /// seconds, and that thumbnail is the entire proof that anything happened — a capture whose
    /// only output is a clipboard you cannot see is indistinguishable from one that silently
    /// failed. `image` is optional for exactly that reason: a failure gets a card too, saying
    /// what went wrong, rather than the same nothing a success used to give.
    struct Shot: Identifiable {
        let id = UUID()
        let image: NSImage?
        let rect: CGRect
        /// One short line under the thumbnail. A slot rather than a fixed string, so an action
        /// can be offered here later without reshaping any of this.
        let note: String
        /// A clip rather than a still. The card gets a play glyph, because both land in the same
        /// corner and "did I take a picture or start recording" has to be answerable at a glance.
        var motion = false
    }

    private(set) var shot: Shot?

    /// The last still capture, kept far longer than its preview.
    ///
    /// The thumbnail is gone in 4.5s, which is nowhere near long enough to look at something,
    /// decide it is wrong, and find the words. This survives two minutes so the useful sequence —
    /// grab the region, think, then ask — actually works. Stills only: the agent reads images, and
    /// handing it a path to a movie it cannot open would be worse than not offering.
    struct Capture {
        let file: URL
        let rect: CGRect
        let at: Date
    }

    private(set) var capture: Capture?

    /// The capture if it is still fresh, consumed on read.
    ///
    /// Consumed on purpose: one capture attaches to one question. Left in place it would ride
    /// along on every later prompt, so a screenshot taken ten minutes ago would silently become
    /// context for something unrelated — which is worse than never attaching, because it is wrong
    /// rather than absent.
    func takeCapture(within: TimeInterval = 120) -> Capture? {
        guard let c = capture, Date().timeIntervalSince(c.at) < within else { return nil }
        capture = nil
        return c
    }

    /// A recording in flight. The rect is kept so the HUD can keep showing what is being
    /// recorded — the region is invisible once the band is gone, and recording a part of the
    /// screen you can no longer see the edges of is the same faith problem the band solved.
    struct Recording {
        let rect: CGRect
        let started: Date
        let file: URL
        let process: Process
    }

    private(set) var recording: Recording?

    /// Put a shot on screen and let it go again after about as long as the system holds its own.
    /// Keyed on the id so a second capture inside the window replaces the first rather than
    /// being cut short by the first one's timer.
    private func show(_ s: Shot) {
        shot = s
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4.5))
            if shot?.id == s.id { shot = nil }
        }
    }

    /// Place the pointer outright. A test seam: composing a region needs the cursor in two
    /// different places, and a stick is the one input a script cannot supply.
    func placeCursor(_ p: CGPoint) {
        // Engages cursor mode and posts drag motion, because it stands in for the stick and a
        // stand-in that skips both is not testing the path it claims to. Without the first, Ⓐ
        // routes to the ring instead of the pointer; without the second, a drag selects nothing.
        if !cursorMode {
            cursorMode = true
            Diag.log("freemode: manual cursor engaged")
        }
        cursor = p
        CGWarpMouseCursorPosition(p)
        if dragging { post(.leftMouseDragged, at: p) }
        lastCursorMove = Date()
    }

    /// R3: mark a corner, then capture.
    ///
    /// Two presses of the same button rather than a modifier: you are already aiming with the
    /// right stick, so the stick pressing in is the shortest path from "there" to "that". The
    /// corners may be given in any order — a rect is normalised from them, so top-left-then-
    /// bottom-right and bottom-right-then-top-left are the same gesture.
    ///
    /// The image goes to the clipboard, not just to a file, because the point of grabbing a region
    /// from a couch is pasting it somewhere — into a Slack reply, or into the agent.
    func markCaptureCorner() {
        guard let first = captureCorner else {
            captureCorner = cursor
            Diag.log("freemode: capture corner at \(Int(cursor.x)),\(Int(cursor.y)) — R3 again for the other")
            return
        }
        captureCorner = nil
        let rect = CGRect(x: min(first.x, cursor.x), y: min(first.y, cursor.y),
                          width: abs(cursor.x - first.x), height: abs(cursor.y - first.y))
        guard rect.width > 8, rect.height > 8 else {
            Diag.log("freemode: capture region too small — cancelled")
            return
        }
        captureRegion(rect)
    }

    /// Cancel a half-made region, so a stray R3 does not leave one armed forever.
    func cancelCapture() {
        guard captureCorner != nil else { return }
        captureCorner = nil
        Diag.log("freemode: capture cancelled")
    }

    private func startRecording(from corner: CGPoint) {
        captureCorner = nil
        let rect = CGRect(x: min(corner.x, cursor.x), y: min(corner.y, cursor.y),
                          width: abs(cursor.x - corner.x), height: abs(cursor.y - corner.y))
        guard rect.width > 8, rect.height > 8 else {
            Diag.log("freemode: record region too small — cancelled")
            return
        }
        let file = FileManager.default.temporaryDirectory
            .appending(path: "mcw-clip-\(Int(Date().timeIntervalSince1970)).mov")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        // -v records until the process is told to stop. No -g: audio would be the room's
        // microphone, which is never what someone framing a rectangle on screen is asking for.
        p.arguments = ["-v", "-R", "\(Int(rect.minX)),\(Int(rect.minY)),"
                       + "\(Int(rect.width)),\(Int(rect.height))", file.path]
        do {
            try p.run()
            recording = Recording(rect: rect, started: Date(), file: file, process: p)
            Diag.log("freemode: recording \(Int(rect.width))x\(Int(rect.height)) at "
                     + "\(Int(rect.minX)),\(Int(rect.minY)) — L3 again to stop")
        } catch {
            Diag.log("freemode: recording failed to start — \(error.localizedDescription)")
            show(Shot(image: nil, rect: rect, note: "recording failed", motion: true))
        }
    }

    /// Stop, then wait for the file OFF the main actor.
    ///
    /// SIGINT rather than terminate(): screencapture finalises the movie on an interrupt and
    /// writes nothing at all on a kill, so the difference between the two signals is the
    /// difference between having the clip and losing it.
    private func stopRecording() {
        guard let r = recording else { return }
        recording = nil
        let elapsed = Date().timeIntervalSince(r.started)
        kill(r.process.processIdentifier, SIGINT)
        Diag.log("freemode: stopping recording after \(String(format: "%.1f", elapsed))s")
        Task.detached(priority: .userInitiated) {
            r.process.waitUntilExit()
            let poster = await Self.poster(of: r.file)
            await MainActor.run { self.finishRecording(r, poster: poster, elapsed: elapsed) }
        }
    }

    private func finishRecording(_ r: Recording, poster: NSImage?, elapsed: TimeInterval) {
        let ok = FileManager.default.fileExists(atPath: r.file.path) && poster != nil
        if ok {
            // The FILE goes on the clipboard, not pixels: a movie has no image flavour, and a
            // file reference is what Slack and Messages turn into an attachment on paste.
            let board = NSPasteboard.general
            board.clearContents()
            board.writeObjects([r.file as NSURL])
        }
        let seconds = Int(elapsed.rounded())
        Diag.log("freemode: recorded \(seconds)s clip — "
                 + (ok ? "on the clipboard, and \(r.file.path)"
                       : "FAILED — no movie written (Screen Recording permission?)"))
        show(Shot(image: poster, rect: r.rect,
                  note: ok ? "\(seconds / 60):\(String(format: "%02d", seconds % 60)) · copied"
                      : "recording failed",
                  motion: true))
    }

    /// A frame from the clip, for the preview. Taken a moment in rather than at zero, because
    /// the first frame of a screen recording is often still mid-fade and reads as a blank card.
    nonisolated private static func poster(of file: URL) async -> NSImage? {
        let asset = AVURLAsset(url: file)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        do {
            let duration = try await asset.load(.duration)
            let at = CMTime(seconds: min(0.4, duration.seconds / 2), preferredTimescale: 600)
            let (cg, _) = try await gen.image(at: at)
            return NSImage(cgImage: cg, size: .zero)
        } catch {
            Diag.log("freemode: could not read a frame from the clip — "
                     + error.localizedDescription)
            return nil
        }
    }

    private func captureRegion(_ rect: CGRect) {
        // screencapture rather than CGWindowListCreateImage: -c puts it straight on the clipboard,
        // and -R takes the region, so the whole job is one call with no bitmap handling here.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        let region = "\(Int(rect.minX)),\(Int(rect.minY)),\(Int(rect.width)),\(Int(rect.height))"
        let file = FileManager.default.temporaryDirectory
            .appending(path: "mcw-region.png").path
        // Both: clipboard for pasting, file so the agent can Read it when asked about the shot.
        p.arguments = ["-x", "-R", region, "-c"]
        let copy = Process()
        copy.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        copy.arguments = ["-x", "-R", region, file]
        do {
            try p.run(); p.waitUntilExit()
            try copy.run(); copy.waitUntilExit()
            let ok = p.terminationStatus == 0
            Diag.log("freemode: captured \(Int(rect.width))x\(Int(rect.height)) at "
                     + "\(Int(rect.minX)),\(Int(rect.minY)) — "
                     + (ok ? "on the clipboard, and \(file)"
                           : "FAILED (screencapture exit \(p.terminationStatus)) — "
                             + "Screen Recording permission?"))
            // The image comes off disk rather than the clipboard: reading back what was actually
            // written proves the capture produced pixels, where trusting the exit status would
            // only prove the process ran.
            let image = ok ? NSImage(contentsOfFile: file) : nil
            if ok { capture = Capture(file: URL(fileURLWithPath: file), rect: rect, at: Date()) }
            show(Shot(image: image, rect: rect,
                      // The note slot earns its keep: the capture is now worth something beyond
                      // the clipboard, and a capability nobody is told about does not exist.
                      note: image != nil ? "copied · LT to ask about it"
                          : "capture failed — check Screen Recording"))
        } catch {
            Diag.log("freemode: capture failed — \(error.localizedDescription)")
            show(Shot(image: nil, rect: rect, note: "capture failed"))
        }
    }

    /// A PNG of the whole desktop, for the cases AX genuinely cannot describe — canvas,
    /// images, custom-drawn controls. Returns nil when Screen Recording is not granted,
    /// which is a real state and is logged rather than guessed at.
    func captureScreen() -> URL? {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "mcw-screen-\(snapshotGeneration).png")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", url.path]
        do { try p.run() } catch {
            Diag.log("agent-ui: screencapture failed to launch — \(error.localizedDescription)")
            return nil
        }
        p.waitUntilExit()
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? Int) ?? 0
        guard p.terminationStatus == 0, size > 0 else {
            Diag.log("agent-ui: screenshot BLOCKED — no Screen Recording permission for this app")
            return nil
        }
        Diag.log("agent-ui: screenshot ok (\(size) bytes)")
        return url
    }

    private static let keyCodes: [String: CGKeyCode] = [
        "enter": 36, "return": 36, "tab": 48, "escape": 53, "esc": 53,
        "delete": 51, "backspace": 51, "space": 49, "up": 126, "down": 125,
        "left": 123, "right": 124,
        // Letters, for the chords that matter: ⌘A select-all before replacing a field.
        "a": 0, "c": 8, "v": 9, "x": 7, "z": 6, "s": 1, "f": 3, "l": 37, "t": 17, "w": 13,
    ]

    private func postKey(_ code: CGKeyCode, flags: CGEventFlags = []) {
        let source = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
        down?.flags = flags
        up?.flags = flags
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    func activate(bundleID: String) {
        // Prompt here rather than at launch: this is the moment the permission is
        // actually needed, which is when a prompt makes sense.
        checkTrust(prompt: true)
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        else { Diag.log("freemode: \(bundleID) not installed"); return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        // Bringing the app forward makes it frontmost, which the observer turns into
        // `active = true` and the first tree walk — so this only has to launch it.
        // The extra refresh covers a cold launch that finishes drawing after that
        // first walk has already run against an empty window.
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(700))
                self.refresh()
            }
        }
    }

    // MARK: Window tiling

    /// Where LT + a D-pad direction snaps the focused window.
    enum Tile { case left, right, full }

    /// ⌘H — hide the frontmost app. LT + ↓, alongside the tiling chords: ← left half, → right
    /// half, ↑ fill, ↓ get it out of the way entirely. Works on our own app too, since when
    /// Modern Codeware is frontmost it IS the frontmost application — the same uniformity the
    /// tiling has, without a self-special-case, because NSRunningApplication.hide() handles both.
    func hideFrontmostApp() {
        // Literally ⌘H, not NSRunningApplication.hide() — that returned false and left the app on
        // screen when tried on both another app and ourselves, whereas the keystroke hits the
        // frontmost app's standard Hide menu item the same way the user pressing ⌘H would. It is
        // also the same mechanism the rest of free mode uses to drive apps (⌘V paste, ⌘⌫ clear),
        // so it inherits the explicit-flags handling those already needed.
        let name = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
        postKey(4, flags: .maskCommand)   // 4 = kVK_ANSI_H
        Diag.log("freemode: hide \(name) — ⌘H")
    }

    /// Quit the frontmost app. Menu + Ⓧ, where Ⓧ already reads as close/delete everywhere else,
    /// so Ⓧ-under-the-modifier is "close the whole thing".
    ///
    /// terminate() rather than a synthetic ⌘Q — the keystroke that worked for ⌘H did NOT quit on
    /// ⌘Q in testing (the app stayed up with no save sheet), whereas terminate() sends the proper
    /// quit request and, like ⌘Q, still lets an app with unsaved work put up its own save prompt
    /// rather than being force-killed. (This is the opposite of hide, where the API was the
    /// unreliable one — so each is on whichever mechanism actually works.)
    func quitFrontmostApp() {
        guard let app = NSWorkspace.shared.frontmostApplication else { return }
        let ok = app.terminate()
        Diag.log("freemode: quit \(app.localizedName ?? "?") — terminate \(ok)")
    }

    /// Move and resize the frontmost app's focused window through the Accessibility API —
    /// left half, right half, or fill. `full` sets the window to the screen's *visible*
    /// frame (below the menu bar, inside the Dock), deliberately NOT macOS's native
    /// zoom/fullscreen: the couch wants a big window it can still tile out of, not a
    /// separate Space it has to escape.
    func tileFocusedWindow(_ tile: Tile) {
        guard let app = NSWorkspace.shared.frontmostApplication else { return }
        // Our own window is tiled directly through NSWindow — AX-on-self is unreliable, and a
        // direct setFrame is immediate and animates. This is what makes LT + d-pad work on
        // Modern Codeware itself, not only on the apps free mode drives.
        if app.bundleIdentifier == Bundle.main.bundleIdentifier {
            tileOwnWindow(tile); return
        }
        guard checkTrust(prompt: false) else { return }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)

        // Focused window first, main window as the fallback for apps that report no
        // focus (a just-activated single-window app).
        var ref: CFTypeRef?
        if AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &ref) != .success {
            AXUIElementCopyAttributeValue(axApp, kAXMainWindowAttribute as CFString, &ref)
        }
        guard let raw = ref, CFGetTypeID(raw) == AXUIElementGetTypeID() else {
            Diag.log("freemode: no window to tile for \(app.localizedName ?? "?")")
            return
        }
        let window = raw as! AXUIElement

        let screen = screenForWindow(window) ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return }
        let vf = axRect(of: screen, visible: true)
        let target: CGRect
        switch tile {
        case .left:  target = CGRect(x: vf.minX, y: vf.minY, width: vf.width / 2, height: vf.height)
        case .right: target = CGRect(x: vf.midX, y: vf.minY, width: vf.width / 2, height: vf.height)
        case .full:  target = vf
        }
        Diag.log("freemode: tile \(tile) \(app.localizedName ?? "?")")

        // Position, then size, then position again. Setting size can make an app recentre
        // or clamp against its old position, so the second position set lands it where it
        // was asked to go regardless of that reflow.
        setPoint(window, kAXPositionAttribute, target.origin)
        setSize(window, target.size)
        setPoint(window, kAXPositionAttribute, target.origin)
    }

    /// Tile our own window via NSWindow directly, in Cocoa (bottom-left) coordinates against
    /// the screen it is on. No AX, no coordinate flip — the frame is native here.
    private func tileOwnWindow(_ tile: Tile) {
        guard let win = NSApp.keyWindow ?? NSApp.mainWindow
                ?? NSApp.windows.first(where: { $0.isVisible }),
              let screen = win.screen ?? NSScreen.main else { return }
        let vf = screen.visibleFrame
        let target: NSRect
        switch tile {
        case .left:  target = NSRect(x: vf.minX, y: vf.minY, width: vf.width / 2, height: vf.height)
        case .right: target = NSRect(x: vf.midX, y: vf.minY, width: vf.width / 2, height: vf.height)
        case .full:  target = vf
        }
        // Immediate, not animated — the AX path tiles other apps instantly, and an animated
        // own-window resize was the one that felt different.
        win.setFrame(target, display: true, animate: false)
        // Log the achieved frame, not just the request: setFrame can be clamped by a minimum
        // window size, and the request alone would hide that.
        Diag.log("freemode: tile \(tile) (own window) — asked "
                 + "\(Int(target.minX)),\(Int(target.minY)) \(Int(target.width))×\(Int(target.height)), "
                 + "got \(Int(win.frame.minX)),\(Int(win.frame.minY)) "
                 + "\(Int(win.frame.width))×\(Int(win.frame.height)); "
                 + "visible \(Int(vf.minX)),\(Int(vf.minY)) \(Int(vf.width))×\(Int(vf.height))")
    }

    private func setPoint(_ el: AXUIElement, _ attr: String, _ p: CGPoint) {
        var p = p
        guard let v = AXValueCreate(.cgPoint, &p) else { return }
        AXUIElementSetAttributeValue(el, attr as CFString, v)
    }
    private func setSize(_ el: AXUIElement, _ s: CGSize) {
        var s = s
        guard let v = AXValueCreate(.cgSize, &s) else { return }
        AXUIElementSetAttributeValue(el, kAXSizeAttribute as CFString, v)
    }

    /// Current window rect in AX (top-left) coordinates, or nil if it will not report.
    private func axFrame(of window: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?, sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeRef) == .success
              else { return nil }
        return Self.rect(pos: posRef, size: sizeRef)
    }

    /// The screen the window mostly sits on, chosen by its centre. Falls back to nil so
    /// the caller can decide the default rather than this guessing one.
    private func screenForWindow(_ window: AXUIElement) -> NSScreen? {
        guard let frame = axFrame(of: window) else { return nil }
        let centre = CGPoint(x: frame.midX, y: frame.midY)
        return NSScreen.screens.first { axRect(of: $0, visible: false).contains(centre) }
    }

    /// A screen's frame in AX space: y measured down from the primary display's top edge.
    /// `visible` excludes the menu bar and Dock, which is what a tiled window should fill.
    private func axRect(of screen: NSScreen, visible: Bool) -> CGRect {
        let f = visible ? screen.visibleFrame : screen.frame
        let primaryMaxY = NSScreen.screens.first { $0.frame.origin == .zero }?.frame.maxY
            ?? NSScreen.screens.map(\.frame.maxY).max() ?? 0
        return CGRect(x: f.minX, y: primaryMaxY - f.maxY, width: f.width, height: f.height)
    }

    /// LB/RB in free mode: hop between running apps the way ⌘-Tab does. Free mode
    /// re-engages on whichever app comes forward, because it follows the frontmost
    /// app rather than a specific launch — so cycling and auto-entry are the same
    /// mechanism seen twice. Our own app is left out of the ring: ☰ is the way home.
    // MARK: App switcher

    struct SwitcherEntry: Identifiable, Equatable {
        let id: pid_t
        let name: String
        let bundleID: String
        let icon: NSImage?
        var favourite = false
        /// Installed but not currently running. Shown dimmed, and committing one launches it.
        var installed = false
        static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    }

    /// Ⓧ in the switcher: also list apps that are installed but not running.
    ///
    /// Off by default because the running set is short and immediately useful, while every
    /// installed app is a long list you mostly do not want. Opt in when the thing you need is not
    /// open yet.
    /// Per-OPEN, not per-session. It never reset, so a single Ⓧ made every subsequent open show
    /// all 124 installed apps — which reads as the default being wrong rather than as a mode
    /// left on. "Show me everything, this time" is the useful scope.
    private(set) var switcherShowsAll = false

    /// How many tiles fit on one row.
    ///
    /// Owned here rather than in the view, because BOTH need it and they must agree: the view
    /// chunks the icons by it, and up/down move by it. Computed once per build from the display
    /// the strip will draw on — two independent copies of this formula would drift and the D-pad
    /// would land on a different tile than the one highlighted.
    private(set) var switcherPerRow = 8

    private func recomputePerRow() {
        let width = (NSScreen.main ?? NSScreen.screens.first)?.frame.width ?? 1440
        // 64pt tile + 10pt gap, against the same 78% of the display the strip is capped to.
        switcherPerRow = max(Int((width * 0.78) / 74), 4)
    }

    func toggleShowAll() {
        switcherShowsAll.toggle()
        let keep = switcherSelection?.bundleID
        buildSwitcher()
        // Hold the highlight on whatever was selected, since the list length just changed under
        // it and an index means something different now.
        if let keep, let moved = switcher.firstIndex(where: { $0.bundleID == keep }) {
            switcherIndex = moved
        }
        Diag.log("freemode: switcher \(switcherShowsAll ? "showing all installed" : "running only")"
                 + " — \(switcher.count) entries")
    }

    /// Installed apps that are not currently running, for the show-all list.
    ///
    /// Read from the two Applications directories rather than via Spotlight: `mdfind` needs an
    /// index this process cannot always read — measured, it returned nothing even for apps that
    /// plainly exist — and a directory listing cannot be wrong about what is on disk.
    private static func installedApps(excluding running: Set<String>) -> [(name: String, bundleID: String, icon: NSImage?)] {
        let dirs = ["/Applications", "/System/Applications",
                    NSHomeDirectory() + "/Applications"]
        var out: [(String, String, NSImage?)] = []
        var seen = Set<String>()
        for dir in dirs {
            let items = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
            for item in items where item.hasSuffix(".app") {
                let path = dir + "/" + item
                guard let bundle = Bundle(path: path),
                      let id = bundle.bundleIdentifier,
                      !running.contains(id), !seen.contains(id) else { continue }
                seen.insert(id)
                let name = String(item.dropLast(4))
                out.append((name, id, NSWorkspace.shared.icon(forFile: path)))
            }
        }
        return out.sorted { $0.0.localizedCaseInsensitiveCompare($1.0) == .orderedAscending }
            .map { (name: $0.0, bundleID: $0.1, icon: $0.2) }
    }

    /// Favourited apps, by bundle id.
    ///
    /// Keyed on bundle id rather than pid because a pid changes every launch and the point of a
    /// favourite is that it outlives one. Persisted for the same reason.
    private(set) var favourites: Set<String> =
        Set(UserDefaults.standard.stringArray(forKey: "switcher.favourites") ?? [])

    /// Ⓨ while the switcher is up.
    func toggleFavourite() {
        guard let entry = switcherSelection else { return }
        if favourites.contains(entry.bundleID) {
            favourites.remove(entry.bundleID)
        } else {
            favourites.insert(entry.bundleID)
        }
        UserDefaults.standard.set(Array(favourites), forKey: "switcher.favourites")
        Diag.log("freemode: \(favourites.contains(entry.bundleID) ? "favourited" : "unfavourited") "
                 + "\(entry.name)")
        // Rebuild so it moves to its new place immediately, and keep the highlight ON it rather
        // than on whatever slid into that index — the thing you just acted on should not vanish
        // from under the cursor.
        let keep = entry.bundleID
        buildSwitcher()
        if let moved = switcher.firstIndex(where: { $0.bundleID == keep }) { switcherIndex = moved }
    }

    /// Empty when closed. ⌘-Tab's model: the bumpers move a highlight and nothing
    /// happens until Ⓐ.
    private(set) var switcher: [SwitcherEntry] = []
    private(set) var switcherIndex = 0
    var switcherOpen: Bool { !switcher.isEmpty }
    var switcherSelection: SwitcherEntry? {
        switcher.indices.contains(switcherIndex) ? switcher[switcherIndex] : nil
    }

    /// LB/RB. Opens the switcher on the first press, then moves the highlight.
    ///
    /// Previously this activated an app per press, which silently did nothing: in free
    /// mode our app is by definition not frontmost, and macOS ignores
    /// `NSRunningApplication.activate()` from a background app. Deferring to Ⓐ fixes
    /// that as a side effect — one activation, and it happens on the press that also
    /// brings us into the foreground path.
    func cycleApp(_ delta: Int) {
        // Opening is not also a move. It used to seed the index to the frontmost app and then
        // apply the delta, so the first press landed one past wherever you already were — which
        // is the least useful place to start. Now a press opens at the leftmost entry, so the
        // apps you favourited are immediately under the cursor and Ⓐ is one press away.
        if switcher.isEmpty {
            buildSwitcher()
            switcherIndex = 0
            Diag.log("freemode: switcher opened → \(switcherSelection?.name ?? "?")")
            return
        }
        switcherIndex = (switcherIndex + delta + switcher.count) % switcher.count
        Diag.log("freemode: switcher → \(switcherSelection?.name ?? "?")")
    }

    /// Up/down in the switcher: same column, one row over.
    ///
    /// Clamped rather than wrapped. Wrapping horizontally is fine — a row is a ring and ⌘-Tab
    /// behaves that way — but jumping from the bottom row to the top is disorienting in a grid,
    /// and landing on the last tile when the final row is short is what you meant anyway.
    func cycleRow(_ delta: Int) {
        guard !switcher.isEmpty else { return }
        let target = switcherIndex + delta * switcherPerRow
        switcherIndex = min(max(target, 0), switcher.count - 1)
        Diag.log("freemode: switcher \(delta > 0 ? "↓" : "↑") → \(switcherSelection?.name ?? "?")")
    }

    private func buildSwitcher() {
        recomputePerRow()
        let apps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular
                && $0.bundleIdentifier != Bundle.main.bundleIdentifier
                && $0.bundleIdentifier != nil }
        switcher = apps.map {
            SwitcherEntry(id: $0.processIdentifier, name: $0.localizedName ?? "?",
                          bundleID: $0.bundleIdentifier ?? "", icon: $0.icon,
                          favourite: favourites.contains($0.bundleIdentifier ?? ""))
        }
        if switcherShowsAll {
            let running = Set(switcher.map(\.bundleID))
            // pid 0 is a safe synthetic id: nothing running owns it, and these entries are
            // addressed by bundle id when committed anyway.
            switcher += Self.installedApps(excluding: running).map {
                SwitcherEntry(id: 0, name: $0.name, bundleID: $0.bundleID, icon: $0.icon,
                              favourite: favourites.contains($0.bundleID), installed: true)
            }
        }
        // Favourites left, then running, then merely installed — three groups in the order you
        // are likely to want them, alphabetical within each.
        switcher.sort {
            if $0.favourite != $1.favourite { return $0.favourite }
            if $0.installed != $1.installed { return !$0.installed }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    /// Ⓐ while the switcher is up.
    func commitSwitcher() {
        guard let entry = switcherSelection else { return }
        switcher = []
        switcherShowsAll = false
        Diag.log("freemode: switching to \(entry.name)")
        // activate(bundleID:) rather than NSRunningApplication.activate(), which does not work
        // from the background — the switcher fires while another app is frontmost.
        activate(bundleID: entry.bundleID)
    }

    /// Ⓑ while the switcher is up.
    func closeSwitcher() {
        guard !switcher.isEmpty else { return }
        switcher = []
        switcherShowsAll = false
        Diag.log("freemode: switcher cancelled")
    }

    // MARK: AX helpers

    nonisolated private static func copy(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success
            ? value : nil
    }
    nonisolated private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        guard let value = copy(element, attribute), let s = value as? String, !s.isEmpty
        else { return nil }
        return s
    }
    nonisolated private static func children(_ element: AXUIElement) -> [AXUIElement] {
        (copy(element, kAXChildrenAttribute as String) as? [AXUIElement]) ?? []
    }
    nonisolated private static func label(_ element: AXUIElement) -> String {
        string(element, kAXTitleAttribute as String)
            ?? string(element, kAXDescriptionAttribute as String)
            ?? string(element, kAXValueAttribute as String)
            ?? ""
    }
    nonisolated private static func canPress(_ element: AXUIElement) -> Bool {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success,
              let list = names as? [String] else { return false }
        return list.contains(kAXPressAction as String)
    }
    nonisolated private static func frame(_ element: AXUIElement) -> CGRect? {
        guard let r = rect(pos: copy(element, kAXPositionAttribute as String),
                           size: copy(element, kAXSizeAttribute as String)) else { return nil }
        // Below a couple of points is a zero-ish frame not worth a ring; the walk relies on this.
        guard r.width > 2, r.height > 2 else { return nil }
        return r
    }

    /// Decode an AXPosition + AXSize pair into a rect, type-checking before every cast.
    ///
    /// These casts were forced — `as! AXValue` — so one misbehaving app that returned an
    /// unexpected type for either attribute would crash the whole overlay. An accessibility walk
    /// reads these attributes off every node of every app it is pointed at, which is exactly the
    /// breadth that eventually meets a value shaped wrong, so it must degrade to "no frame" rather
    /// than take the process down. `AXValueGetValue` is checked too: it returns false on a type
    /// mismatch instead of filling the struct.
    nonisolated private static func rect(pos: CFTypeRef?, size: CFTypeRef?) -> CGRect? {
        // The typeID checks are the guard; after them the casts cannot fail, which is what makes
        // them safe rather than the "in practice" safety a bare `as!` would rely on. (`as?` is a
        // compile error on CF types — it always succeeds — so the explicit typeID check is how the
        // intent is expressed.)
        guard let pos, let size,
              CFGetTypeID(pos) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID()
              else { return nil }
        var origin = CGPoint.zero, s = CGSize.zero
        guard AXValueGetValue(pos as! AXValue, .cgPoint, &origin),
              AXValueGetValue(size as! AXValue, .cgSize, &s) else { return nil }
        return CGRect(origin: origin, size: s)
    }
}
