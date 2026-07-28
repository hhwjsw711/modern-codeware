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
    struct Target: Identifiable {
        let id = UUID()
        let element: AXUIElement
        let frame: CGRect          // screen coordinates, AX (top-left) origin
        let label: String
        let role: String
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
        didSet { active ? startPolling() : stopPolling() }
    }
    private var poll: Timer?

    var focused: Target? { targets.indices.contains(focus) ? targets[focus] : nil }

    /// The other app redraws constantly, so a captured element list is stale almost
    /// immediately. Polling is crude but the AX walk measured 0.26s on Slack, and
    /// there is no notification that covers "anything moved".
    private func startPolling() {
        stopPolling()
        poll = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }
    private func stopPolling() { poll?.invalidate(); poll = nil }

    // MARK: Enumeration

    private static let actionable: Set<String> = [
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
        Diag.log("freemode: accessibility trusted = \(trusted)")
        return trusted
    }

    func refresh() {
        guard checkTrust(prompt: false) else {
            targets = []
            return
        }
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
        appName = app.localizedName ?? ""

        var found: [Target] = []
        walk(AXUIElementCreateApplication(app.processIdentifier), depth: 0, into: &found)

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
        Diag.log("freemode: \(appName) — \(targets.count) targets, focus \(focus)")
    }

    private func walk(_ element: AXUIElement, depth: Int, into out: inout [Target]) {
        if out.count > 400 || depth > 45 { return }
        let role = Self.string(element, kAXRoleAttribute) ?? ""
        if Self.actionable.contains(role), let frame = Self.frame(element),
           Self.canPress(element) {
            // Many Electron elements have no title at all; the role is a poor
            // label but an empty ring caption is worse.
            let text = Self.label(element)
            let fallback = role.hasPrefix("AX") ? String(role.dropFirst(2)) : role
            out.append(Target(element: element, frame: frame,
                              label: text.isEmpty ? fallback : text, role: role))
        }
        for child in Self.children(element) { walk(child, depth: depth + 1, into: &out) }
    }

    // MARK: Navigation

    enum Direction { case up, down, left, right }

    /// Spatial, not index-based. Moving right should land on what is visually to the
    /// right, which reading order only approximates.
    func move(_ direction: Direction) {
        guard let current = focused, targets.count > 1 else { return }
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
        let result = AXUIElementPerformAction(target.element, kAXPressAction as CFString)
        Diag.log("freemode: press \(target.label.prefix(30)) -> \(result == .success ? "ok" : "failed \(result.rawValue)")")
        // The press usually changes the UI, so the index is stale immediately.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { self.refresh() }
    }

    /// Clipboard plus synthetic ⌘V. AX insertion does not work in Electron apps,
    /// and the pasteboard is restored afterwards so we do not eat what was there.
    func insert(_ text: String) {
        let pasteboard = NSPasteboard.general
        let saved = pasteboard.string(forType: .string)
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)

        let source = CGEventSource(stateID: .combinedSessionState)
        let v: CGKeyCode = 9   // 'v'
        let down = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
        Diag.log("freemode: pasted \(text.count) chars into \(appName)")

        // Restore after the paste has been consumed.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            if let saved {
                pasteboard.clearContents()
                pasteboard.setString(saved, forType: .string)
            }
        }
    }

    func activate(bundleID: String) {
        // Prompt here rather than at launch: this is the moment the permission is
        // actually needed, which is when a prompt makes sense.
        checkTrust(prompt: true)
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        else { Diag.log("freemode: \(bundleID) not installed"); return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in
            Task { @MainActor in
                // Give the app a moment to draw before enumerating it.
                try? await Task.sleep(for: .milliseconds(700))
                self.active = true
                self.focus = 0
                self.refresh()
            }
        }
    }

    // MARK: AX helpers

    private static func copy(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success
            ? value : nil
    }
    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        guard let value = copy(element, attribute), let s = value as? String, !s.isEmpty
        else { return nil }
        return s
    }
    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        (copy(element, kAXChildrenAttribute as String) as? [AXUIElement]) ?? []
    }
    private static func label(_ element: AXUIElement) -> String {
        string(element, kAXTitleAttribute as String)
            ?? string(element, kAXDescriptionAttribute as String)
            ?? string(element, kAXValueAttribute as String)
            ?? ""
    }
    private static func canPress(_ element: AXUIElement) -> Bool {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success,
              let list = names as? [String] else { return false }
        return list.contains(kAXPressAction as String)
    }
    private static func frame(_ element: AXUIElement) -> CGRect? {
        guard let p = copy(element, kAXPositionAttribute as String),
              let s = copy(element, kAXSizeAttribute as String) else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &origin)
        AXValueGetValue(s as! AXValue, .cgSize, &size)
        guard size.width > 2, size.height > 2 else { return nil }
        return CGRect(origin: origin, size: size)
    }
}
