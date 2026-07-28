// axprobe — measure Accessibility tree quality for a running app.
//
// The question this answers: can voice/controller target elements SEMANTICALLY
// in this app, or is the tree too thin and we need OCR fallback?
//
// The number that matters is "labeled actionable" — elements you could plausibly
// say the name of. A rich AX tree makes "click Send" trivial; a thin one means
// every target is an unnamed AXGroup and you're back to pixels.
//
// Usage: axprobe "Slack"   |   axprobe "Google Chrome"   |   axprobe --frontmost

import Foundation
import Cocoa
import ApplicationServices

func line(_ s: String = "") { print(s); fflush(stdout) }

guard AXIsProcessTrustedWithOptions(
    [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
) else {
    line("Accessibility permission NOT granted.")
    line("A prompt should have appeared — grant it, then rerun.")
    line("System Settings > Privacy & Security > Accessibility")
    exit(1)
}

let args = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("--") }
let wantFrontmost = CommandLine.arguments.contains("--frontmost")

let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
var target: NSRunningApplication?

if wantFrontmost {
    target = NSWorkspace.shared.frontmostApplication
} else if let name = args.first {
    target = running.first { ($0.localizedName ?? "").lowercased().contains(name.lowercased()) }
}

guard let app = target, let pid = Optional(app.processIdentifier) else {
    line("Usage: axprobe \"App Name\"  |  axprobe --frontmost")
    line()
    line("Running apps:")
    for a in running.sorted(by: { ($0.localizedName ?? "") < ($1.localizedName ?? "") }) {
        line("  - \(a.localizedName ?? "?")")
    }
    exit(1)
}

line("target: \(app.localizedName ?? "?") (pid \(pid), \(app.bundleIdentifier ?? "no bundle id"))")
line()

func attr(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success else { return nil }
    return v
}
func str(_ e: AXUIElement, _ name: String) -> String? {
    guard let v = attr(e, name) else { return nil }
    if let s = v as? String, !s.isEmpty { return s }
    return nil
}
func kids(_ e: AXUIElement) -> [AXUIElement] {
    (attr(e, kAXChildrenAttribute as String) as? [AXUIElement]) ?? []
}

// Roles a user could plausibly aim at by voice.
let actionableRoles: Set<String> = [
    "AXButton", "AXTextField", "AXTextArea", "AXLink", "AXMenuItem", "AXCheckBox",
    "AXRadioButton", "AXPopUpButton", "AXComboBox", "AXRow", "AXCell", "AXTabGroup",
    "AXSlider", "AXDisclosureTriangle", "AXStaticText", "AXImage",
]

var total = 0
var roleCounts: [String: Int] = [:]
var actionableTotal = 0
var actionableLabeled = 0
var samples: [String] = []
var maxDepth = 0

let NODE_CAP = 25_000
let DEPTH_CAP = 60

func walk(_ e: AXUIElement, _ depth: Int) {
    if total >= NODE_CAP || depth > DEPTH_CAP { return }
    total += 1
    maxDepth = max(maxDepth, depth)

    let role = str(e, kAXRoleAttribute as String) ?? "AXUnknown"
    roleCounts[role, default: 0] += 1

    // A label is anything a person could say out loud to mean "that one".
    let label = str(e, kAXTitleAttribute as String)
        ?? str(e, kAXDescriptionAttribute as String)
        ?? str(e, kAXValueAttribute as String)

    if actionableRoles.contains(role) {
        actionableTotal += 1
        if let l = label {
            actionableLabeled += 1
            if samples.count < 30 {
                let clipped = l.count > 60 ? String(l.prefix(60)) + "…" : l
                samples.append("  \(role.padding(toLength: 20, withPad: " ", startingAt: 0)) \(clipped.replacingOccurrences(of: "\n", with: " "))")
            }
        }
    }
    for c in kids(e) { walk(c, depth + 1) }
}

let axApp = AXUIElementCreateApplication(pid)
let started = ProcessInfo.processInfo.systemUptime
walk(axApp, 0)
let elapsed = ProcessInfo.processInfo.systemUptime - started

line("== TREE ==")
line("nodes walked      : \(total)\(total >= NODE_CAP ? " (HIT CAP — tree is larger)" : "")")
line("max depth         : \(maxDepth)")
line("walk time         : \(String(format: "%.2f", elapsed))s")
if elapsed > 1.0 {
    line("  ^ slow. Rebuilding this per-utterance would be noticeable; cache and")
    line("    refresh on AX notifications instead of walking on demand.")
}

line()
line("== TARGETABILITY ==")
let pct = actionableTotal > 0 ? Double(actionableLabeled) / Double(actionableTotal) * 100 : 0
line("actionable elems  : \(actionableTotal)")
line("...with a label   : \(actionableLabeled)  (\(String(format: "%.0f", pct))%)")
line()
switch pct {
case 70...:
    line("VERDICT: rich tree. Semantic voice targeting will work well here.")
case 40..<70:
    line("VERDICT: usable but patchy. Expect OCR fallback for the gaps.")
default:
    line("VERDICT: thin. Voice targeting by AX alone won't cut it — OCR needed.")
}

line()
line("== TOP ROLES ==")
for (r, c) in roleCounts.sorted(by: { $0.value > $1.value }).prefix(12) {
    line("  \(String(c).padding(toLength: 7, withPad: " ", startingAt: 0)) \(r)")
}

line()
line("== SAMPLE LABELED TARGETS ==")
if samples.isEmpty {
    line("  (none — nothing addressable by name)")
} else {
    for s in samples { line(s) }
}
