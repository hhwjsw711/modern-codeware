// padprobe — inspect what macOS's GameController framework sees.
// Usage:
//   swift padprobe.swift          capability dump + haptic test
//   swift padprobe.swift --watch  dump, then live input (handler + polling)
//
// Runs as a real NSApplication: macOS routes controller input to the active
// app, and a bare CLI tool with only RunLoop.main.run() often gets nothing.

import Foundation
import AppKit
import GameController
import CoreHaptics

let watchMode = CommandLine.arguments.contains("--watch")

// A window is not cosmetic here: macOS only routes controller input to the
// ACTIVE app, and a terminal-launched process can't activate itself. Clicking
// a real window is what makes this process active.
final class LogWindow {
    let window: NSWindow
    let textView: NSTextView
    private let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)

    init() {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 620),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered, defer: false)
        window.title = "PadProbe — click me, then press buttons"
        let scroll = NSScrollView(frame: window.contentView!.bounds)
        scroll.autoresizingMask = [.width, .height]
        scroll.hasVerticalScroller = true
        textView = NSTextView(frame: scroll.bounds)
        textView.isEditable = false
        textView.font = font
        textView.autoresizingMask = [.width]
        scroll.documentView = textView
        window.contentView!.addSubview(scroll)
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    func append(_ s: String) {
        textView.textStorage?.append(NSAttributedString(
            string: s + "\n",
            attributes: [.font: font, .foregroundColor: NSColor.textColor]))
        textView.scrollToEndOfDocument(nil)
    }
}

var logWindow: LogWindow?

func line(_ s: String = "") { print(s); fflush(stdout); logWindow?.append(s) }
func head(_ s: String) { line(); line("== \(s) ==") }

func dump(_ c: GCController) {
    head("DEVICE")
    line("vendorName        : \(c.vendorName ?? "nil")")
    line("productCategory   : \(c.productCategory)")
    line("isAttachedToDevice: \(c.isAttachedToDevice)")

    head("PROFILE")
    var profiles: [String] = []
    if c.extendedGamepad != nil { profiles.append("GCExtendedGamepad") }
    if c.physicalInputProfile is GCDualSenseGamepad { profiles.append("GCDualSenseGamepad") }
    if c.physicalInputProfile is GCDualShockGamepad { profiles.append("GCDualShockGamepad") }
    if c.physicalInputProfile is GCXboxGamepad { profiles.append("GCXboxGamepad") }
    line("profiles          : \(profiles.isEmpty ? "NONE (raw HID only?)" : profiles.joined(separator: ", "))")

    let p = c.physicalInputProfile
    line("buttons (\(p.allButtons.count)): \(p.buttons.keys.sorted().joined(separator: ", "))")
    line("axes    (\(p.allAxes.count)): \(p.axes.keys.sorted().joined(separator: ", "))")
    line("dpads   (\(p.allDpads.count)): \(p.dpads.keys.sorted().joined(separator: ", "))")

    if let eg = c.extendedGamepad {
        line("leftTrigger analog : \(eg.leftTrigger.isAnalog)")
        line("rightTrigger analog: \(eg.rightTrigger.isAnalog)")
        line("has Options        : \(eg.buttonOptions != nil)")
        line("has Home           : \(eg.buttonHome != nil)")
    }

    head("EXTRAS")
    if let b = c.battery {
        line("battery           : \(Int(b.batteryLevel * 100))% state=\(b.batteryState.rawValue)")
    } else { line("battery           : nil") }
    line("light             : \(c.light != nil ? "YES" : "nil")")
    line("motion/gyro       : \(c.motion != nil ? "YES" : "nil")")

    head("HAPTICS")
    guard let h = c.haptics else {
        line("haptics           : NOT SUPPORTED  <-- buzz-notifications are out")
        return
    }
    line("haptics           : SUPPORTED")
    line("localities        : \(h.supportedLocalities.map(\.rawValue).sorted().joined(separator: ", "))")

    guard let engine = h.createEngine(withLocality: .default) else {
        line("engine            : FAILED to create"); return
    }
    do {
        try engine.start()
        let ev = CHHapticEvent(
            eventType: .hapticContinuous,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: 1.0),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.5),
            ],
            relativeTime: 0, duration: 0.6)
        let player = try engine.makePlayer(with: try CHHapticPattern(events: [ev], parameters: []))
        line("engine            : started — FIRING 0.6s BUZZ NOW")
        try player.start(atTime: CHHapticTimeImmediate)
        Thread.sleep(forTimeInterval: 1.2)
        engine.stop()
        line(">>> Feel it? That answers the haptic-notification question.")
    } catch {
        line("engine            : ERROR \(error)")
    }
}

var pollTimer: Timer?
var heartbeatTimer: Timer?
var lastSnapshot = ""
var pollCount = 0

func watch(_ c: GCController) {
    head("WATCH — press buttons; Ctrl-C to quit")
    line("[H] = change handler fired   [P] = polled state")
    line("If only [P] lines appear, the handler is the problem, not input delivery.")
    line("If NEITHER appears, input isn't reaching this process at all.")
    line()

    c.physicalInputProfile.valueDidChangeHandler = { profile, element in
        var name = "?"
        for (k, v) in profile.elements where v === element { name = k }
        if let b = element as? GCControllerButtonInput, b.isPressed || b.value > 0.01 {
            line("[H] \(name.padding(toLength: max(26, name.count), withPad: " ", startingAt: 0)) value=\(String(format: "%.2f", b.value))")
        } else if let d = element as? GCControllerDirectionPad,
                  abs(d.xAxis.value) > 0.15 || abs(d.yAxis.value) > 0.15 {
            line("[H] \(name.padding(toLength: max(26, name.count), withPad: " ", startingAt: 0)) x=\(String(format: "%+.2f", d.xAxis.value)) y=\(String(format: "%+.2f", d.yAxis.value))")
        }
    }

    // Heartbeat: proves the timer is alive, shows whether macOS considers us the
    // active app, and prints raw values even when they're zero. If polls climb but
    // values stay 0.00 while appActive=false, that's the whole diagnosis.
    heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { _ in
        let eg = c.extendedGamepad
        let a = eg?.buttonA.value ?? -1
        let lt = eg?.leftTrigger.value ?? -1
        let lsx = eg?.leftThumbstick.xAxis.value ?? -1
        line(String(format: "[hb] appActive=%@ bundled=%@ polls=%d  A=%.2f LT=%.2f LSx=%+.2f",
                    NSApp.isActive ? "YES" : "NO",
                    Bundle.main.bundleIdentifier != nil ? "YES" : "NO",
                    pollCount, a, lt, lsx))
    }

    // Independent cross-check: sample state directly instead of waiting for callbacks.
    pollTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
        pollCount += 1
        guard let eg = c.extendedGamepad else { return }
        var active: [String] = []
        for (name, btn) in eg.buttons where btn.isPressed { active.append(name) }
        if abs(eg.leftThumbstick.xAxis.value) > 0.2 || abs(eg.leftThumbstick.yAxis.value) > 0.2 {
            active.append("LS(\(String(format: "%+.1f,%+.1f", eg.leftThumbstick.xAxis.value, eg.leftThumbstick.yAxis.value)))")
        }
        if abs(eg.rightThumbstick.xAxis.value) > 0.2 || abs(eg.rightThumbstick.yAxis.value) > 0.2 {
            active.append("RS(\(String(format: "%+.1f,%+.1f", eg.rightThumbstick.xAxis.value, eg.rightThumbstick.yAxis.value)))")
        }
        let snap = active.sorted().joined(separator: " ")
        if snap != lastSnapshot {
            lastSnapshot = snap
            if !snap.isEmpty { line("[P] \(snap)") }
        }
    }
}

func onConnect(_ c: GCController) {
    dump(c)
    if watchMode { watch(c) } else { line(); line("Done. Ctrl-C to exit.") }
}

NotificationCenter.default.addObserver(
    forName: .GCControllerDidConnect, object: nil, queue: .main
) { note in
    if let c = note.object as? GCController { line("\n[connected]"); onConnect(c) }
}
NotificationCenter.default.addObserver(
    forName: .GCControllerDidDisconnect, object: nil, queue: .main
) { _ in line("\n[disconnected]") }

line("padprobe — GameController framework (NSApplication mode)")
line("macOS sees \(GCController.controllers().count) controller(s) at launch.")
if let c = GCController.controllers().first {
    onConnect(c)
} else {
    line("Waiting for a controller…")
}
// The whole free-mode design depends on this: input must keep arriving while
// Chrome/Slack/Meet is frontmost, not just when our own window has focus.
GCController.shouldMonitorBackgroundEvents = true
line("shouldMonitorBackgroundEvents = true")

GCController.startWirelessControllerDiscovery {}

// Become a real, foreground-activated app so input is routed here.
let app = NSApplication.shared
app.setActivationPolicy(.regular)
logWindow = LogWindow()
app.activate()
app.run()
