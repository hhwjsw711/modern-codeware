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
    case nearest(roles: Set<String>, contains: String?, String)

    var label: String {
        switch self {
        case .key(_, _, let l, _): l
        case .nearest(_, _, let l): l
        }
    }
}

enum AppActions {
    // Keycodes, named so the tables below read as the shortcuts they are.
    private static let a: CGKeyCode = 0, c: CGKeyCode = 8, k: CGKeyCode = 40
    private static let l: CGKeyCode = 37, t: CGKeyCode = 17, w: CGKeyCode = 13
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
                .paste: .key(t, cmd, "new tab"),
                .remove: .key(w, cmd, "close tab"),
                .left: .key(left, cmdAlt, "prev tab"),
                .right: .key(right, cmdAlt, "next tab"),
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
            (.select, "a.circle"), (.paste, "y.circle"), (.remove, "x.circle"),
            (.up, "arrowtriangle.up"), (.down, "arrowtriangle.down"),
            (.left, "arrowtriangle.left"), (.right, "arrowtriangle.right"),
        ]
        return order.compactMap { intent, symbol in
            table[intent].map { (symbol, $0.label) }
        }
    }
}
