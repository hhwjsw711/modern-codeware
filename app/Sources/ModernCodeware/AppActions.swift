import CoreGraphics

/// Per-app chords: LB held, plus a face button or a D-pad direction.
///
/// The generic ring can reach anything eventually, which is exactly the problem — the things you do
/// a hundred times a session in one app deserve one press, and CONTROLS already says so ("frequency
/// determines placement"). This is that, scoped per application.
///
/// MOSTLY THE APP'S OWN SHORTCUTS, deliberately. Slack's jump-to is ⌘K; sending that keystroke needs
/// no accessibility tree, survives a truncated walk, and does not rot when Slack relabels a button.
/// A spatial action — "the reply thread nearest my cursor" — cannot be a keystroke, so it exists too,
/// but it is the exception rather than the pattern. Prefer `.key` wherever the app has one.
enum AppAction {
    /// Forward a keystroke the app already understands. `palette` marks the ones that open a
    /// keyboard-driven surface — a jump-to, a command palette, an address bar — after which the pad
    /// must get out of the way: the D-pad becomes real arrow keys, Ⓐ becomes Return, and the ring
    /// hides because it would be naming a target the app is no longer listening to.
    ///
    /// DECLARED rather than detected, because detection does not work here. Slack's focused element
    /// reports as an AXGroup, so no role test distinguishes its open switcher from ordinary
    /// content — and treating any focused element as text would break Chrome, whose AXWebArea is
    /// always focused. The action knows what it opens; nothing else does.
    case key(CGKeyCode, CGEventFlags, String, palette: Bool = false)
    /// Click the nearest element to the cursor matching these roles, and optionally a label
    /// substring. Powerful and fragile — see the loud-failure note in `Model.appAction`.
    ///
    /// `modifiers` because a plain click is not always the interesting one: ⌘-clicking the nearest
    /// link is "open that to read next", which no Chrome shortcut expresses — the keyboard can only
    /// act on what already has focus, and this acts on what you are POINTING AT.
    case nearest(roles: Set<String>, contains: String?, String, modifiers: CGEventFlags = [])

    var label: String {
        switch self {
        case .key(_, _, let l, _): l
        case .nearest(_, _, let l, _): l
        }
    }
}

enum AppActions {
    // Keycodes, named so the tables below read as the shortcuts they are.
    private static let a: CGKeyCode = 0, c: CGKeyCode = 8, k: CGKeyCode = 40
    private static let l: CGKeyCode = 37, t: CGKeyCode = 17, w: CGKeyCode = 13
    private static let f: CGKeyCode = 3
    /// `[` — ⌘[ is Back in every Mac browser.
    private static let bracket: CGKeyCode = 33
    private static let up: CGKeyCode = 126, down: CGKeyCode = 125
    private static let left: CGKeyCode = 123, right: CGKeyCode = 124
    private static let cmd: CGEventFlags = .maskCommand
    private static let cmdShift: CGEventFlags = [.maskCommand, .maskShift]
    private static let cmdAlt: CGEventFlags = [.maskCommand, .maskAlternate]
    private static let altShift: CGEventFlags = [.maskAlternate, .maskShift]

    /// Kept deliberately small. A per-app table is a maintenance surface that rots when an app
    /// ships a redesign, so it covers the three applications actually lived in rather than being a
    /// framework for apps nobody opens.
    static func actions(for bundleID: String) -> [PadIntent: AppAction] {
        switch bundleID {
        case "com.tinyspeck.slackmacgap":
            return [
                .select: .key(k, cmd, "jump to…", palette: true),
                .remove: .key(a, cmdShift, "all unreads"),
                // The one that cannot be a keystroke: Slack has no shortcut for "open the thread I
                // am looking at", and it is the single most common thing to want.
                .paste: .nearest(roles: ["AXButton", "AXStaticText", "AXGroup"],
                                 contains: "repl", "reply nearest"),
                .up: .key(up, altShift, "prev unread"),
                .down: .key(down, altShift, "next unread"),
            ]
        case "com.google.Chrome":
            return [
                .select: .key(l, cmd, "address bar", palette: true),
                // BACK IS A BROWSER'S MOST-PRESSED CONTROL and it had no chord at all. Ⓑ already
                // means back everywhere else in this console, so there is nothing to learn, and a
                // face button rather than a direction reflects how often it is wanted.
                .back: .key(bracket, cmd, "back"),
                // The spatial one, for the same reason Slack has one: it is the action with no
                // keyboard equivalent. ⌘-click opens a link in a background tab — "queue that to
                // read next" — and the keyboard can only ever act on what already has focus, where
                // this acts on what the pointer is NEAR. Ⓨ is the cursor-relative action in every
                // app that has one, so its position is consistent rather than arbitrary.
                .paste: .nearest(roles: ["AXLink"], contains: nil, "link → new tab",
                                 modifiers: .maskCommand),
                .remove: .key(w, cmd, "close tab"),
                .left: .key(left, cmdAlt, "prev tab"),
                .right: .key(right, cmdAlt, "next tab"),
                // ↑ opens a new tab, ↓ searches inside this one: up is outward to something else,
                // down is deeper into what is already here. Find is declared a palette because
                // after ⌘F, Ⓐ as Return means "next match" and Ⓑ as Escape closes the bar.
                .up: .key(t, cmd, "new tab"),
                .down: .key(f, cmd, "find on page", palette: true),
            ]
        case "com.linear":
            return [
                .select: .key(k, cmd, "command palette", palette: true),
                .paste: .key(c, [], "new issue"),
            ]
        default:
            return [:]
        }
    }

    /// What the card shows while LB is held, in a stable order so the list does not reshuffle
    /// between presses.
    static func summary(for bundleID: String) -> [(String, String)] {
        let table = actions(for: bundleID)
        let order: [(PadIntent, String)] = [
            (.select, "a.circle"), (.back, "b.circle"),
            (.paste, "y.circle"), (.remove, "x.circle"),
            (.up, "arrowtriangle.up"), (.down, "arrowtriangle.down"),
            (.left, "arrowtriangle.left"), (.right, "arrowtriangle.right"),
        ]
        return order.compactMap { intent, symbol in
            table[intent].map { (symbol, $0.label) }
        }
    }
}
